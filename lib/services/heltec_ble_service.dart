import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:tunga/services/sos_alert_dedup.dart';

/// Talks BLE to a paired Heltec WiFi LoRa 32 unit running the AGAKBAY
/// firmware (see firmware/agakbay_heltec/agakbay_heltec.ino). The UUIDs
/// here must match the ones defined in that sketch exactly.
///
/// Singleton so the connection survives navigation between screens, same
/// pattern as [AgakController].
class HeltecBleService extends ChangeNotifier {
  HeltecBleService._();

  static final HeltecBleService instance = HeltecBleService._();

  // Two boards, two distinct advertised names — flashed permanently onto
  // whichever physical unit takes that role (see firmware/agakbay_heltec's
  // DEVICE_NAME). A phone connects to the name matching its OWN user's
  // role, so a hiker's phone never accidentally pairs with a nearby
  // tour guide's unit, or vice versa.
  static const String hikerDeviceName = 'AGAKBAY-Hiker';
  static const String guideDeviceName = 'AGAKBAY-TourGuide';
  static final Guid _serviceUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0001',
  );
  static final Guid _locationCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0002',
  );
  static final Guid _sosCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0003',
  );
  static final Guid _hikeInfoCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0004',
  );
  // Notified by the firmware when THIS board receives a neighbor's SOS
  // over LoRa — the offline hiker-to-guide relay path, no internet
  // involved anywhere in the chain.
  static final Guid _sosRelayCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0005',
  );
  // "I Can't Continue" — same relay shape as SOS above, but for a hiker
  // stopping partway through an active hike rather than an emergency.
  static final Guid _stopCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0006',
  );
  static final Guid _stopRelayCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0007',
  );
  // The guide's acknowledgment of an ended hike, travelling back over LoRa
  // to the hiker: the guide's phone writes it, the hiker's board notifies.
  static final Guid _stopAckCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0008',
  );
  static final Guid _stopAckRelayCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b0009',
  );
  // The phone keeps its own device up to date with "N|<name>" and
  // "L|<lat>|<lng>", so an SOS from the device's physical button goes out
  // over LoRa right away with the real name and the phone's GPS.
  static final Guid _phoneInfoCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b000a',
  );
  // Guide side: an SOS that reached this phone over the internet, written
  // to the device so it beeps and shows it the same as a LoRa SOS. The
  // device never re-broadcasts it over LoRa.
  static final Guid _sosAlertCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b000b',
  );
  // Notified when the device's physical SOS button is pressed, so the
  // phone also sends that SOS over the internet.
  static final Guid _sosButtonCharUuid = Guid(
    'd64d4a5c-8ad6-4b71-9f1a-3e6c9f2b000c',
  );

  /// The reason sent with an SOS from the device's physical button. The
  /// firmware uses the same text, so both copies of it match.
  static const String buttonSosReason = 'SOS button';

  BluetoothDevice? _device;
  String? _lastDeviceId;
  String? _lastDeviceName;
  BluetoothCharacteristic? _sosChar;
  BluetoothCharacteristic? _stopChar;
  BluetoothCharacteristic? _stopAckChar;
  BluetoothCharacteristic? _hikeInfoChar;
  BluetoothCharacteristic? _phoneInfoChar;
  BluetoothCharacteristic? _sosAlertChar;
  StreamSubscription<List<int>>? _sosButtonSub;
  StreamSubscription<BluetoothConnectionState>? _connectionSub;
  StreamSubscription<List<int>>? _locationSub;
  StreamSubscription<List<int>>? _sosRelaySub;
  StreamSubscription<List<int>>? _stopRelaySub;
  StreamSubscription<List<int>>? _stopAckRelaySub;
  StreamSubscription<List<ScanResult>>? _scanSub;

  BluetoothConnectionState _connectionState =
      BluetoothConnectionState.disconnected;
  bool _isScanning = false;
  double? _lastLatitude;
  double? _lastLongitude;
  DateTime? _lastFixAt;
  String? _lastError;

  // The most recent SOS relayed to this board over LoRa from another
  // Heltec — set with zero internet/cellular signal involved.
  String? _lastRelaySenderName;
  String? _lastRelayReason;
  bool _lastRelayHasFix = false;
  double? _lastRelayLatitude;
  double? _lastRelayLongitude;
  DateTime? _lastRelayAt;
  // True when the last relayed SOS is the LoRa copy of an SOS that
  // already alerted over the internet (see SosAlertDedup).
  bool _lastRelayAlreadyAlerted = false;

  // What this phone last told its device about itself (see
  // [updateOwnerName] / [updatePhoneLocation]) — re-sent on reconnect.
  String? _ownerName;
  double? _phoneLatitude;
  double? _phoneLongitude;
  DateTime? _phoneLocationSentAt;
  static const Duration _phoneLocationInterval = Duration(seconds: 20);

  // Screens that can send an SOS over the internet when the device's
  // physical button is pressed. The newest (top-most screen) goes first;
  // a handler returns false to pass it to the next one.
  final List<bool Function()> _buttonSosHandlers = <bool Function()>[];
  DateTime? _lastButtonSosAt;
  DateTime? get lastButtonSosAt => _lastButtonSosAt;

  bool get isConnected =>
      _connectionState == BluetoothConnectionState.connected;
  String? get deviceId => _device?.remoteId.str ?? _lastDeviceId;
  String? get deviceName => _lastDeviceName;
  bool get isScanning => _isScanning;
  double? get lastLatitude => _lastLatitude;
  double? get lastLongitude => _lastLongitude;
  DateTime? get lastFixAt => _lastFixAt;
  String? get lastError => _lastError;
  String? get lastRelaySenderName => _lastRelaySenderName;
  // Null when the sender's firmware/app predates SOS reasons.
  String? get lastRelayReason => _lastRelayReason;
  // False means the sender's device had no GPS fix yet when it sent this
  // SOS — treat lastRelayLatitude/Longitude as meaningless (0,0) in that
  // case, never as a real location.
  bool get lastRelayHasFix => _lastRelayHasFix;
  double? get lastRelayLatitude => _lastRelayLatitude;
  double? get lastRelayLongitude => _lastRelayLongitude;
  DateTime? get lastRelayAt => _lastRelayAt;
  bool get lastRelayAlreadyAlerted => _lastRelayAlreadyAlerted;
  // The guide tapped Acknowledge for the last relayed SOS: its map pin goes
  // away. A new SOS arriving resets this.
  bool _lastRelayAcknowledged = false;
  bool get lastRelayAcknowledged => _lastRelayAcknowledged;

  /// Marks the last relayed SOS as handled by the guide (removes its pin).
  /// With [senderName], only if that SOS came from them — used when the
  /// internet copy of the same SOS is acknowledged.
  void acknowledgeRelaySos({String? senderName}) {
    final current = _lastRelaySenderName;
    if (current == null || _lastRelayAcknowledged) return;
    if (senderName != null &&
        current.trim().toLowerCase() != senderName.trim().toLowerCase()) {
      return;
    }
    _lastRelayAcknowledged = true;
    notifyListeners();
  }

  // The most recent "I Can't Continue" relayed to this board over LoRa —
  // same no-internet-involved path as the SOS relay above.
  String? _lastStopRelaySenderName;
  String? _lastStopRelayReason;
  DateTime? _lastStopRelayAt;
  String? get lastStopRelaySenderName => _lastStopRelaySenderName;
  String? get lastStopRelayReason => _lastStopRelayReason;
  DateTime? get lastStopRelayAt => _lastStopRelayAt;

  // Hiker side: the guide's acknowledgment heard over LoRa.
  String? _lastStopAckName;
  DateTime? _lastStopAckAt;

  // Guide side: hikers this phone already acknowledged over the device, so
  // the offline card can show it as done without any internet round trip.
  final Set<String> _stopAcksSent = <String>{};

  static String _nameKey(String name) => name.trim().toLowerCase();

  /// True if the guide's acknowledgment for [hikerName] arrived over LoRa
  /// after [since] (when this hiker ended their hike).
  bool stopAcknowledgedOverLoraFor(String hikerName, {DateTime? since}) {
    final name = _lastStopAckName;
    final at = _lastStopAckAt;
    if (name == null || at == null) return false;
    if (_nameKey(name) != _nameKey(hikerName)) return false;
    return since == null || at.isAfter(since);
  }

  bool stopAckSentFor(String hikerName) =>
      _stopAcksSent.contains(_nameKey(hikerName));

  /// [isGuide] picks which physical unit's name to scan for — a tour
  /// guide's phone must never pair with a hiker's device, or vice versa.
  Future<void> connect({
    required bool isGuide,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (isConnected || _isScanning) return;
    final targetName = isGuide ? guideDeviceName : hikerDeviceName;
    _lastError = null;
    if (!await FlutterBluePlus.isSupported) {
      _lastError = 'This phone does not support Bluetooth Low Energy.';
      notifyListeners();
      return;
    }

    _isScanning = true;
    notifyListeners();

    try {
      final foundDevice = Completer<BluetoothDevice?>();

      _scanSub = FlutterBluePlus.scanResults.listen((results) {
        for (final result in results) {
          if (result.device.platformName == targetName ||
              result.advertisementData.advName == targetName) {
            final advertisedName = result.advertisementData.advName.trim();
            final platformName = result.device.platformName.trim();
            _lastDeviceName = advertisedName.isNotEmpty
                ? advertisedName
                : platformName;
            if (!foundDevice.isCompleted) {
              foundDevice.complete(result.device);
            }
            break;
          }
        }
      });

      await FlutterBluePlus.startScan(
        withNames: [targetName],
        timeout: timeout,
      );

      final device = await foundDevice.future.timeout(
        timeout,
        onTimeout: () => null,
      );
      await FlutterBluePlus.stopScan();
      await _scanSub?.cancel();
      _isScanning = false;

      if (device == null) {
        _lastError = 'No $targetName found nearby. Make sure it is on.';
        notifyListeners();
        return;
      }

      _device = device;
      _lastDeviceId = device.remoteId.str;
      _connectionSub = device.connectionState.listen(_onConnectionStateChanged);
      await device.connect(timeout: timeout);
      await _discoverCharacteristics(device);
    } catch (error) {
      _lastError = 'Could not connect to the Heltec device: $error';
    } finally {
      _isScanning = false;
      notifyListeners();
    }
  }

  Future<void> _discoverCharacteristics(BluetoothDevice device) async {
    final services = await device.discoverServices();
    final service = services.firstWhere(
      (service) => service.uuid == _serviceUuid,
      orElse: () => throw StateError('AGAKBAY service not found on device.'),
    );

    for (final characteristic in service.characteristics) {
      if (characteristic.uuid == _locationCharUuid) {
        await characteristic.setNotifyValue(true);
        _locationSub = characteristic.lastValueStream.listen(_onLocationData);
      } else if (characteristic.uuid == _sosCharUuid) {
        _sosChar = characteristic;
      } else if (characteristic.uuid == _hikeInfoCharUuid) {
        _hikeInfoChar = characteristic;
      } else if (characteristic.uuid == _sosRelayCharUuid) {
        await characteristic.setNotifyValue(true);
        _sosRelaySub = characteristic.lastValueStream.listen(_onSosRelayData);
      } else if (characteristic.uuid == _stopCharUuid) {
        _stopChar = characteristic;
      } else if (characteristic.uuid == _stopRelayCharUuid) {
        await characteristic.setNotifyValue(true);
        _stopRelaySub = characteristic.lastValueStream.listen(_onStopRelayData);
      } else if (characteristic.uuid == _stopAckCharUuid) {
        _stopAckChar = characteristic;
      } else if (characteristic.uuid == _stopAckRelayCharUuid) {
        await characteristic.setNotifyValue(true);
        _stopAckRelaySub = characteristic.lastValueStream.listen(
          _onStopAckRelayData,
        );
      } else if (characteristic.uuid == _phoneInfoCharUuid) {
        _phoneInfoChar = characteristic;
      } else if (characteristic.uuid == _sosAlertCharUuid) {
        _sosAlertChar = characteristic;
      } else if (characteristic.uuid == _sosButtonCharUuid) {
        await characteristic.setNotifyValue(true);
        // onValueReceived, not lastValueStream: lastValueStream replays the
        // last cached value when listened to, which after a reconnect would
        // look like a fresh button press and send a second SOS.
        _sosButtonSub = characteristic.onValueReceived.listen(
          _onSosButtonData,
        );
      }
    }

    // A freshly (re)connected device knows nothing about this phone yet.
    final name = _ownerName;
    if (name != null) unawaited(_writePhoneInfo('N|$name'));
    _phoneLocationSentAt = null;
    final lat = _phoneLatitude;
    final lng = _phoneLongitude;
    if (lat != null && lng != null) updatePhoneLocation(lat, lng);
  }

  void _onConnectionStateChanged(BluetoothConnectionState state) {
    _connectionState = state;
    if (state == BluetoothConnectionState.disconnected) {
      _sosChar = null;
      _stopChar = null;
      _stopAckChar = null;
      _hikeInfoChar = null;
      _phoneInfoChar = null;
      _sosAlertChar = null;
      unawaited(_locationSub?.cancel());
      unawaited(_sosRelaySub?.cancel());
      unawaited(_stopRelaySub?.cancel());
      unawaited(_stopAckRelaySub?.cancel());
      unawaited(_sosButtonSub?.cancel());
    }
    notifyListeners();
  }

  void _onLocationData(List<int> bytes) {
    if (bytes.isEmpty) return;
    // Firmware sends "lat,lon" as plain ASCII, e.g. "14.599512,120.984222".
    final text = utf8.decode(bytes, allowMalformed: true);
    final parts = text.split(',');
    if (parts.length != 2) return;
    final lat = double.tryParse(parts[0]);
    final lon = double.tryParse(parts[1]);
    if (lat == null || lon == null) return;
    _lastLatitude = lat;
    _lastLongitude = lon;
    _lastFixAt = DateTime.now();
    notifyListeners();
  }

  /// Firmware sends "hikerName|hasFix|lat|lon|reason" the moment this board
  /// receives an SOS relayed over LoRa from another Heltec — this is the
  /// entire offline hiker-to-guide path arriving with zero internet
  /// involved. hasFix is "0" or "1": the sender's device may not have had
  /// a GPS lock yet, in which case lat/lon are meaningless placeholders
  /// (0,0) that must not be shown or plotted as a real location. reason is
  /// missing entirely when relayed from older firmware.
  void _onSosRelayData(List<int> bytes) {
    if (bytes.isEmpty) return;
    final text = utf8.decode(bytes, allowMalformed: true);
    final parts = text.split('|');
    if (parts.length < 4) return;
    final lat = double.tryParse(parts[2]);
    final lon = double.tryParse(parts[3]);
    if (lat == null || lon == null) return;
    final reason = parts.length > 4 ? parts.sublist(4).join('|').trim() : '';
    _lastRelayReason = reason.isEmpty ? null : reason;
    _lastRelaySenderName = parts[0];
    _lastRelayHasFix = parts[1] == '1';
    _lastRelayLatitude = lat;
    _lastRelayLongitude = lon;
    _lastRelayAt = DateTime.now();
    _lastRelayAcknowledged = false;
    _lastRelayAlreadyAlerted = !SosAlertDedup.instance.claimLora(parts[0]);
    notifyListeners();
  }

  /// Firmware notifies `BTN|count` when the device's physical SOS button
  /// is pressed. The device has already sent it over LoRa; this lets the
  /// phone send it over the internet too.
  void _onSosButtonData(List<int> bytes) {
    if (bytes.isEmpty) return;
    _lastButtonSosAt = DateTime.now();
    for (final handler in _buttonSosHandlers.reversed.toList()) {
      if (handler()) break;
    }
    notifyListeners();
  }

  /// Registers a screen that can send the device button's SOS over the
  /// internet. Return false from [handler] to let an older screen take it.
  void addButtonSosHandler(bool Function() handler) {
    _buttonSosHandlers.add(handler);
  }

  void removeButtonSosHandler(bool Function() handler) {
    _buttonSosHandlers.remove(handler);
  }

  /// Tells the device this phone's user's name, used when its physical SOS
  /// button is pressed.
  void updateOwnerName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _ownerName) return;
    _ownerName = trimmed;
    unawaited(_writePhoneInfo('N|$trimmed'));
  }

  /// Gives the device the phone's latest GPS position (at most every 20
  /// seconds), so an SOS from its physical button carries a location even
  /// though the device's own GPS module is unreliable.
  void updatePhoneLocation(double latitude, double longitude) {
    _phoneLatitude = latitude;
    _phoneLongitude = longitude;
    final sentAt = _phoneLocationSentAt;
    if (sentAt != null &&
        DateTime.now().difference(sentAt) < _phoneLocationInterval) {
      return;
    }
    if (_phoneInfoChar == null) return;
    _phoneLocationSentAt = DateTime.now();
    unawaited(
      _writePhoneInfo(
        'L|${latitude.toStringAsFixed(6)}|${longitude.toStringAsFixed(6)}',
      ),
    );
  }

  Future<bool> _writePhoneInfo(String payload) async {
    final characteristic = _phoneInfoChar;
    if (characteristic == null) return false;
    try {
      await characteristic.write(utf8.encode(payload), withoutResponse: false);
      return true;
    } catch (error) {
      debugPrint('Could not update device with phone info: $error');
      return false;
    }
  }

  /// Guide side: makes the device beep and show an SOS that reached this
  /// phone over the internet, the same way it shows one heard over LoRa.
  /// The device does not send it out over LoRa again.
  Future<bool> sendSosAlert({
    required String hikerName,
    required String? reason,
    double? latitude,
    double? longitude,
  }) async {
    final characteristic = _sosAlertChar;
    if (characteristic == null) return false;
    final hasFix = latitude != null && longitude != null;
    try {
      await characteristic.write(
        utf8.encode(
          'ALERT|$hikerName|${hasFix ? 1 : 0}|'
          '${(latitude ?? 0).toStringAsFixed(6)}|'
          '${(longitude ?? 0).toStringAsFixed(6)}|${reason ?? ''}',
        ),
        withoutResponse: false,
      );
      return true;
    } catch (error) {
      debugPrint('Could not forward SOS alert to the device: $error');
      return false;
    }
  }

  /// Firmware sends "hikerName|reason" the moment this board receives an
  /// "I Can't Continue" relayed over LoRa from another Heltec — same
  /// no-internet path as the SOS relay above, for a hiker stopping
  /// partway through an active hike rather than an emergency.
  void _onStopRelayData(List<int> bytes) {
    if (bytes.isEmpty) return;
    final text = utf8.decode(bytes, allowMalformed: true);
    final separator = text.indexOf('|');
    if (separator == -1) return;
    _lastStopRelaySenderName = text.substring(0, separator);
    _lastStopRelayReason = text.substring(separator + 1);
    _lastStopRelayAt = DateTime.now();
    notifyListeners();
  }

  /// Firmware sends just "hikerName" when this board hears the guide's
  /// "ACK|hikerName" over LoRa. Every board in range hears it — the hiker
  /// screen decides whether the name is its own (see
  /// [stopAcknowledgedOverLoraFor]).
  void _onStopAckRelayData(List<int> bytes) {
    if (bytes.isEmpty) return;
    final name = utf8.decode(bytes, allowMalformed: true).trim();
    if (name.isEmpty) return;
    _lastStopAckName = name;
    _lastStopAckAt = DateTime.now();
    notifyListeners();
  }

  /// Guide side: tells [hikerName]'s device over LoRa that the guide saw
  /// their ended-hike message, for when neither side has signal.
  Future<bool> sendStopAck({required String hikerName}) async {
    final characteristic = _stopAckChar;
    if (characteristic == null) return false;
    try {
      await characteristic.write(
        utf8.encode('ACK|$hikerName'),
        withoutResponse: false,
      );
      _stopAcksSent.add(_nameKey(hikerName));
      notifyListeners();
      return true;
    } catch (error) {
      _lastError = 'Failed to send acknowledgment over BLE: $error';
      notifyListeners();
      return false;
    }
  }

  /// Writes an SOS trigger to the Heltec so it broadcasts the alert over
  /// LoRa even though this phone has no internet connection. Coordinates
  /// come from THIS phone's own GPS, not the device's — the Heltec's
  /// onboard GPS module is unreliable on the current hardware, so the
  /// device just relays these numbers over LoRa rather than measuring
  /// its own location. The phone's GPS works with zero signal too, so
  /// this doesn't compromise the "no internet needed" requirement.
  ///
  /// [reason] goes last in the payload so the firmware's fixed-size LoRa
  /// buffer can only ever truncate it, never the coordinates before it.
  Future<bool> sendSos({
    String hikerName = 'Hiker',
    required double latitude,
    required double longitude,
    required String reason,
  }) async {
    final characteristic = _sosChar;
    if (characteristic == null) {
      _lastError = 'Not connected to a Heltec device.';
      notifyListeners();
      return false;
    }
    try {
      await characteristic.write(
        utf8.encode(
          'SOS|$hikerName|${latitude.toStringAsFixed(6)}|${longitude.toStringAsFixed(6)}|$reason',
        ),
        withoutResponse: false,
      );
      return true;
    } catch (error) {
      _lastError = 'Failed to send SOS over BLE: $error';
      notifyListeners();
      return false;
    }
  }

  /// Writes an "I Can't Continue" trigger to the Heltec so it relays the
  /// stop reason over LoRa to the guide's device, the same offline path
  /// [sendSos] uses. Not an emergency — see HikeRoomService.stopHiking.
  Future<bool> sendStop({
    String hikerName = 'Hiker',
    required String reason,
  }) async {
    final characteristic = _stopChar;
    if (characteristic == null) {
      _lastError = 'Not connected to a Heltec device.';
      notifyListeners();
      return false;
    }
    try {
      await characteristic.write(
        utf8.encode('STOP|$hikerName|$reason'),
        withoutResponse: false,
      );
      return true;
    } catch (error) {
      _lastError = 'Failed to send stop-hiking over BLE: $error';
      notifyListeners();
      return false;
    }
  }

  /// Sends the current hike's guide and mountain name — for a hiker's
  /// device, so its OLED can show who's guiding and where, even with no
  /// one looking at the phone.
  Future<bool> sendHikerInfo({
    required String guideName,
    required String mountainName,
  }) {
    return _writeHikeInfo('H|$guideName|$mountainName');
  }

  /// Sends the mountain name and live participant count — for a tour
  /// guide's device, whose OLED shows the group instead of a single guide
  /// name (they already know who they are).
  Future<bool> sendGuideInfo({
    required String mountainName,
    required int participantCount,
  }) {
    return _writeHikeInfo('G|$mountainName|$participantCount');
  }

  Future<bool> _writeHikeInfo(String payload) async {
    final characteristic = _hikeInfoChar;
    if (characteristic == null) return false;
    try {
      await characteristic.write(utf8.encode(payload), withoutResponse: false);
      return true;
    } catch (error) {
      _lastError = 'Failed to send hike info over BLE: $error';
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    await _locationSub?.cancel();
    await _sosRelaySub?.cancel();
    await _stopRelaySub?.cancel();
    await _stopAckRelaySub?.cancel();
    await _sosButtonSub?.cancel();
    await _connectionSub?.cancel();
    await _device?.disconnect();
    _device = null;
    _sosChar = null;
    _stopChar = null;
    _stopAckChar = null;
    _hikeInfoChar = null;
    _phoneInfoChar = null;
    _sosAlertChar = null;
    _connectionState = BluetoothConnectionState.disconnected;
    notifyListeners();
  }
}
