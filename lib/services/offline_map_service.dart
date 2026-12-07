import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Service for managing offline map support
class OfflineMapService {
  static const String tileUrlTemplate =
      'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

  /// OSM's tile usage policy requires an identifying User-Agent. Requests
  /// with the default `Dart/x (dart:io)` or a `com.example.*` package name
  /// get served an "Access blocked" image — with HTTP 200, so it looks like
  /// a valid tile and was being cached to disk.
  static const String userAgentPackageName = 'com.agakbay.tunga';
  static const String userAgent =
      'AGAKBAY/1.0 (+https://github.com/noejohn/AGAKBAY)';
  static const Map<String, String> tileHeaders = {'User-Agent': userAgent};

  /// Bumped from `offline_maps` so tiles cached while blocked are discarded.
  static const String _cacheDirName = 'offline_maps_v2';
  static const String _legacyCacheDirName = 'offline_maps';

  late Directory _offlineMapDir;
  bool _isInitialized = false;

  static Future<Directory>? _tileDirectoryFuture;

  /// Where downloaded tiles live.
  ///
  /// Uses the app *support* directory, not the cache directory: Android
  /// treats the cache directory as disposable and wipes it when storage runs
  /// low or the user taps "Clear cache", which made every hike re-download
  /// a mountain that was already saved. Tiles from the old cache location
  /// are moved over once, so nothing already downloaded is lost.
  static Future<Directory> getTileCacheDirectory() {
    return _tileDirectoryFuture ??= _resolveTileDirectory();
  }

  @visibleForTesting
  static void resetTileDirectoryForTesting() {
    _tileDirectoryFuture = null;
  }

  static Future<Directory> _resolveTileDirectory() async {
    final supportDir = await getApplicationSupportDirectory();
    final tileDir = Directory('${supportDir.path}/$_cacheDirName');

    try {
      final cacheDir = await getApplicationCacheDirectory();

      final legacy = Directory('${cacheDir.path}/$_legacyCacheDirName');
      if (await legacy.exists()) {
        await legacy.delete(recursive: true);
      }

      final oldTileDir = Directory('${cacheDir.path}/$_cacheDirName');
      if (await oldTileDir.exists() && !await tileDir.exists()) {
        await supportDir.create(recursive: true);
        await oldTileDir.rename(tileDir.path);
      }
    } catch (e) {
      debugPrint('Could not migrate old tile cache: $e');
    }

    return tileDir;
  }

  static String tilePath(String cacheDirectoryPath, int x, int y, int z) {
    return '$cacheDirectoryPath/$z/$x/$y.png';
  }

  /// Initialize the offline map service
  Future<void> initialize() async {
    if (_isInitialized) return;

    try {
      _offlineMapDir = await getTileCacheDirectory();

      if (!await _offlineMapDir.exists()) {
        await _offlineMapDir.create(recursive: true);
      }

      _isInitialized = true;
    } catch (e) {
      debugPrint('Error initializing offline map service: $e');
    }
  }

  /// Get cached tile or fetch from network
  Future<File> getTile(int x, int y, int z) async {
    if (!_isInitialized) await initialize();

    try {
      final file = File(tilePath(_offlineMapDir.path, x, y, z));
      if (await file.exists()) {
        return file;
      }

      final response = await http.get(
        Uri.parse(_generateTileUrl(x, y, z)),
        headers: tileHeaders,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Tile request failed with status ${response.statusCode}',
          uri: Uri.parse(_generateTileUrl(x, y, z)),
        );
      }

      await file.parent.create(recursive: true);
      return await file.writeAsBytes(response.bodyBytes, flush: true);
    } catch (e) {
      debugPrint('Error getting tile: $e');
      rethrow;
    }
  }

  /// Tiles covering [areas] at [zoomLevels] that are not on disk yet, in
  /// zoom-priority order and without duplicates (areas may overlap).
  ///
  /// Each area is a map with keys 'minLat', 'maxLat', 'minLng', 'maxLng'.
  /// Each returned tile is a map with keys 'x', 'y', 'z'.
  Future<List<Map<String, int>>> findMissingTiles({
    required List<Map<String, double>> areas,
    required List<int> zoomLevels,
  }) async {
    if (!_isInitialized) await initialize();

    final seen = <String>{};
    final missing = <Map<String, int>>[];
    for (final z in zoomLevels) {
      for (final area in areas) {
        final tiles = _getTilesForBounds(
          area['minLat']!,
          area['maxLat']!,
          area['minLng']!,
          area['maxLng']!,
          z,
        );
        for (final tile in tiles) {
          final x = tile['x']!;
          final y = tile['y']!;
          if (!seen.add('$z/$x/$y')) continue;
          if (await File(tilePath(_offlineMapDir.path, x, y, z)).exists()) {
            continue;
          }
          missing.add({'x': x, 'y': y, 'z': z});
        }
      }
    }
    return missing;
  }

  /// Pre-download map tiles for offline use. Only tiles that are not already
  /// saved are requested, so a mountain that was fully downloaded before
  /// costs no network traffic at all.
  ///
  /// [areas] — bounding boxes with keys 'minLat', 'maxLat', 'minLng', 'maxLng'.
  /// [zoomLevels] list of zoom levels to cache, in priority order — earlier
  /// entries finish first. Callers racing a timeout (e.g. a loading screen
  /// at the trailhead) should put the zoom level they'll actually display
  /// first, since a cutoff partway through would otherwise leave whichever
  /// level was queued last with nothing cached at all.
  /// [missingTiles] — pass the result of [findMissingTiles] to skip scanning
  /// the disk a second time.
  ///
  /// [onProgress] reports (newly downloaded, tiles that were missing).
  /// Returns the number of tiles newly downloaded.
  Future<int> preCacheTiles({
    required List<Map<String, double>> areas,
    required List<int> zoomLevels,
    List<Map<String, int>>? missingTiles,
    void Function(int downloaded, int total)? onProgress,
    // OSM's volunteer servers forbid heavy bulk downloading; keep this low.
    int concurrency = 2,
  }) async {
    if (!_isInitialized) await initialize();

    int totalDownloaded = 0;

    try {
      final tiles =
          missingTiles ??
          await findMissingTiles(areas: areas, zoomLevels: zoomLevels);
      final totalTiles = tiles.length;

      for (var i = 0; i < tiles.length; i += concurrency) {
        final batch = tiles.skip(i).take(concurrency);
        await Future.wait(
          batch.map((tile) async {
            try {
              await getTile(tile['x']!, tile['y']!, tile['z']!);
              totalDownloaded++;
              onProgress?.call(totalDownloaded, totalTiles);
            } catch (e) {
              debugPrint('Failed to cache tile: $e');
            }
          }),
        );
      }
    } catch (e) {
      debugPrint('Error pre-caching tiles: $e');
    }

    return totalDownloaded;
  }

  /// Generate tile URL for OpenStreetMap
  String _generateTileUrl(int x, int y, int z) {
    return tileUrlTemplate
        .replaceAll('{z}', z.toString())
        .replaceAll('{x}', x.toString())
        .replaceAll('{y}', y.toString());
  }

  /// Get tiles that cover a geographic bounding box
  List<Map<String, int>> _getTilesForBounds(
    double minLat,
    double maxLat,
    double minLng,
    double maxLng,
    int z,
  ) {
    final tiles = <Map<String, int>>[];
    final minTile = _latLngToTile(maxLat, minLng, z);
    final maxTile = _latLngToTile(minLat, maxLng, z);

    for (int x = minTile['x']!; x <= maxTile['x']!; x++) {
      for (int y = minTile['y']!; y <= maxTile['y']!; y++) {
        tiles.add({'x': x, 'y': y});
      }
    }

    return tiles;
  }

  /// Convert latitude/longitude to tile coordinates
  Map<String, int> _latLngToTile(double lat, double lng, int z) {
    final n = math.pow(2, z).toInt();
    final x = (((lng + 180) / 360) * n).floor();
    final latRad = lat * (math.pi / 180);
    final y =
        (((1 - math.log(math.tan(latRad) + 1 / math.cos(latRad)) / math.pi) /
                    2) *
                n)
            .floor();

    return {'x': x, 'y': y};
  }

  /// Check if tile is cached
  Future<bool> isTileCached(int x, int y, int z) async {
    if (!_isInitialized) await initialize();

    try {
      return await File(tilePath(_offlineMapDir.path, x, y, z)).exists();
    } catch (e) {
      return false;
    }
  }

  /// Get cache size in MB
  Future<double> getCacheSizeInMB() async {
    if (!_isInitialized) await initialize();

    try {
      if (!await _offlineMapDir.exists()) {
        return 0.0;
      }

      int totalSize = 0;
      await for (final file in _offlineMapDir.list(recursive: true)) {
        if (file is File) {
          totalSize += await file.length();
        }
      }

      return totalSize / (1024 * 1024); // Convert to MB
    } catch (e) {
      debugPrint('Error getting cache size: $e');
      return 0.0;
    }
  }

  /// Clear offline map cache
  Future<void> clearCache() async {
    if (!_isInitialized) await initialize();

    try {
      if (await _offlineMapDir.exists()) {
        await _offlineMapDir.delete(recursive: true);
      }
      await _offlineMapDir.create(recursive: true);
    } catch (e) {
      debugPrint('Error clearing cache: $e');
    }
  }

  /// Check network connectivity
  Future<bool> hasNetworkConnection() async {
    try {
      final result = await InternetAddress.lookup('google.com');
      return result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}
