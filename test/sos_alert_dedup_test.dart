import 'package:flutter_test/flutter_test.dart';
import 'package:tunga/services/hike_room_service.dart';
import 'package:tunga/services/sos_alert_dedup.dart';

RoomSosEvent _event({
  String id = 'e1',
  String senderId = 'hiker',
  String status = 'sent',
  DateTime? createdAt,
}) => RoomSosEvent(
  id: id,
  senderId: senderId,
  senderName: 'Juan',
  latitude: 7,
  longitude: 125,
  status: status,
  createdAt: createdAt,
);

void main() {
  final t0 = DateTime(2026, 12, 3, 9);

  group('SosAlertDedup', () {
    test('internet then LoRa copy of one SOS alerts once', () {
      final dedup = SosAlertDedup();
      expect(dedup.claimInternet('e1', 'Juan', now: t0), isTrue);
      expect(
        dedup.claimLora('juan ', now: t0.add(const Duration(seconds: 20))),
        isFalse,
      );
    });

    test('LoRa then internet copy of one SOS alerts once', () {
      final dedup = SosAlertDedup();
      expect(dedup.claimLora('Juan', now: t0), isTrue);
      expect(
        dedup.claimInternet(
          'e1',
          'Juan',
          now: t0.add(const Duration(seconds: 5)),
        ),
        isFalse,
      );
    });

    test('the same internet event seen by two screens alerts once', () {
      final dedup = SosAlertDedup();
      expect(dedup.claimInternet('e1', 'Juan', now: t0), isTrue);
      expect(dedup.claimInternet('e1', 'Juan', now: t0), isFalse);
    });

    test('a second, separate SOS from the same hiker still alerts', () {
      final dedup = SosAlertDedup();
      final later = t0.add(const Duration(seconds: 40));
      expect(dedup.claimInternet('e1', 'Juan', now: t0), isTrue);
      expect(dedup.claimLora('Juan', now: t0), isFalse); // pairs with e1
      expect(dedup.claimInternet('e2', 'Juan', now: later), isTrue);
      expect(dedup.claimLora('Juan', now: later), isFalse); // pairs with e2
    });

    test('copies too far apart are treated as separate SOS', () {
      final dedup = SosAlertDedup();
      expect(dedup.claimInternet('e1', 'Juan', now: t0), isTrue);
      expect(
        dedup.claimLora('Juan', now: t0.add(const Duration(minutes: 5))),
        isTrue,
      );
    });

    test('different hikers never cancel each other out', () {
      final dedup = SosAlertDedup();
      expect(dedup.claimInternet('e1', 'Juan', now: t0), isTrue);
      expect(dedup.claimLora('Maria', now: t0), isTrue);
    });
  });

  group('isFreshIncomingRoomSos', () {
    test('a new SOS from someone else is fresh', () {
      expect(
        isFreshIncomingRoomSos(
          _event(createdAt: t0),
          myUid: 'guide',
          now: t0.add(const Duration(minutes: 1)),
        ),
        isTrue,
      );
    });

    test('a just-written SOS with no server time yet counts as new', () {
      expect(isFreshIncomingRoomSos(_event(), myUid: 'guide'), isTrue);
    });

    test('acknowledged, own, or old SOS are not alerted', () {
      expect(
        isFreshIncomingRoomSos(
          _event(status: 'acknowledged', createdAt: t0),
          myUid: 'guide',
          now: t0,
        ),
        isFalse,
      );
      expect(
        isFreshIncomingRoomSos(
          _event(senderId: 'guide', createdAt: t0),
          myUid: 'guide',
          now: t0,
        ),
        isFalse,
      );
      expect(
        isFreshIncomingRoomSos(
          _event(createdAt: t0),
          myUid: 'guide',
          now: t0.add(const Duration(minutes: 30)),
        ),
        isFalse,
      );
    });
  });
}
