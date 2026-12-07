import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:tunga/services/offline_map_service.dart';

class _FakePathProviderPlatform extends PathProviderPlatform {
  _FakePathProviderPlatform(this.cachePath, this.supportPath);

  final String cachePath;
  final String supportPath;

  @override
  Future<String?> getApplicationCachePath() async => cachePath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OfflineMapService tile cache', () {
    late Directory temporaryDirectory;
    late String cachePath;
    late String supportPath;
    late PathProviderPlatform originalPathProvider;

    Future<void> writeTile(String root, int x, int y, int z) async {
      final tile = File(OfflineMapService.tilePath(root, x, y, z));
      await tile.parent.create(recursive: true);
      await tile.writeAsBytes([1, 2, 3]);
    }

    setUp(() async {
      originalPathProvider = PathProviderPlatform.instance;
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'offline_map_service_test_',
      );
      cachePath = '${temporaryDirectory.path}/cache';
      supportPath = '${temporaryDirectory.path}/support';
      PathProviderPlatform.instance = _FakePathProviderPlatform(
        cachePath,
        supportPath,
      );
      OfflineMapService.resetTileDirectoryForTesting();
    });

    tearDown(() async {
      PathProviderPlatform.instance = originalPathProvider;
      OfflineMapService.resetTileDirectoryForTesting();
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test('tilePath builds the zoom/x/y PNG path', () {
      expect(
        OfflineMapService.tilePath('/cache/offline_maps', 12, 34, 8),
        '/cache/offline_maps/8/12/34.png',
      );
    });

    test('tiles are stored in the support directory, not the cache', () async {
      final dir = await OfflineMapService.getTileCacheDirectory();
      expect(dir.path, '$supportPath/offline_maps_v2');
    });

    test('isTileCached reports whether the matching tile file exists', () async {
      final service = OfflineMapService();

      expect(await service.isTileCached(12, 34, 8), isFalse);

      await writeTile('$supportPath/offline_maps_v2', 12, 34, 8);

      expect(await service.isTileCached(12, 34, 8), isTrue);
      expect(await service.isTileCached(12, 35, 8), isFalse);
    });

    test('tiles from the old cache location are migrated, not lost', () async {
      await writeTile('$cachePath/offline_maps_v2', 12, 34, 8);

      final service = OfflineMapService();

      expect(await service.isTileCached(12, 34, 8), isTrue);
      expect(await Directory('$cachePath/offline_maps_v2').exists(), isFalse);
    });

    test('findMissingTiles skips saved tiles and overlapping areas', () async {
      final service = OfflineMapService();
      // A small box near Mt. Pulag at zoom 15.
      const area = {
        'minLat': 16.58,
        'maxLat': 16.59,
        'minLng': 120.88,
        'maxLng': 120.89,
      };

      final allMissing = await service.findMissingTiles(
        areas: [area, area],
        zoomLevels: const [15],
      );
      expect(allMissing, isNotEmpty);
      // The duplicate area must not double the tile list.
      final single = await service.findMissingTiles(
        areas: [area],
        zoomLevels: const [15],
      );
      expect(allMissing.length, single.length);

      for (final tile in allMissing) {
        await writeTile(
          '$supportPath/offline_maps_v2',
          tile['x']!,
          tile['y']!,
          tile['z']!,
        );
      }

      final afterSaving = await service.findMissingTiles(
        areas: [area],
        zoomLevels: const [15],
      );
      expect(afterSaving, isEmpty);

      // Fully saved area → nothing to download.
      expect(
        await service.preCacheTiles(areas: [area], zoomLevels: const [15]),
        0,
      );
    });
  });
}
