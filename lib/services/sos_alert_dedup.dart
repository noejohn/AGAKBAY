import 'package:firebase_auth/firebase_auth.dart';
import 'package:tunga/services/hike_room_service.dart';

/// An internet SOS worth popping up for the guide: still pending, sent by
/// someone else, and recent — so opening the room later doesn't replay
/// alerts from earlier in the day. A just-written event may not have its
/// server timestamp yet (null), which counts as new.
bool isFreshIncomingRoomSos(
  RoomSosEvent event, {
  String? myUid,
  DateTime? now,
  Duration maxAge = const Duration(minutes: 10),
}) {
  if (event.status == 'acknowledged') return false;
  final uid = myUid ?? FirebaseAuth.instance.currentUser?.uid;
  if (event.senderId.isNotEmpty && event.senderId == uid) return false;
  final createdAt = event.createdAt;
  if (createdAt == null) return true;
  return (now ?? DateTime.now()).difference(createdAt) <= maxAge;
}

/// Makes sure one SOS alerts the guide once, even though it travels two
/// ways at the same time: over the internet (a Firestore SOS event) and
/// over LoRa (relayed by the guide's own device).
///
/// It is also shared by the Hike Room screen and Hiking Mode, which can be
/// open at the same time (Hiking Mode is pushed on top of the room), so
/// whichever screen sees an internet SOS first is the only one to pop it
/// up and to forward it to the device.
///
/// Matching across the two paths is by sender name: a LoRa SOS carries no
/// user id. Each copy pairs with at most one copy from the OTHER path, so
/// a hiker who sends a second, separate SOS a minute later still alerts.
class SosAlertDedup {
  SosAlertDedup({this.window = const Duration(minutes: 2)});

  static final SosAlertDedup instance = SosAlertDedup();

  /// How far apart the internet and LoRa copies of one SOS may arrive.
  final Duration window;

  final Set<String> _seenEventIds = <String>{};
  final Map<String, DateTime> _unpairedInternet = <String, DateTime>{};
  final Map<String, DateTime> _unpairedLora = <String, DateTime>{};

  static String _key(String name) => name.trim().toLowerCase();

  /// True the first time an internet SOS [eventId] is seen and it is not
  /// the internet copy of a LoRa SOS that already alerted.
  bool claimInternet(String eventId, String senderName, {DateTime? now}) {
    if (!_seenEventIds.add(eventId)) return false;
    final at = now ?? DateTime.now();
    final key = _key(senderName);
    if (_takeIfRecent(_unpairedLora, key, at)) return false;
    _unpairedInternet[key] = at;
    return true;
  }

  /// True unless this LoRa SOS is the LoRa copy of an internet SOS that
  /// already alerted.
  bool claimLora(String senderName, {DateTime? now}) {
    final at = now ?? DateTime.now();
    final key = _key(senderName);
    if (_takeIfRecent(_unpairedInternet, key, at)) return false;
    _unpairedLora[key] = at;
    return true;
  }

  bool _takeIfRecent(Map<String, DateTime> from, String key, DateTime at) {
    final earlier = from[key];
    if (earlier == null) return false;
    from.remove(key);
    return at.difference(earlier).abs() <= window;
  }
}
