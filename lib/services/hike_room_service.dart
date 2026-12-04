import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:firebase_auth/firebase_auth.dart';

enum HikeRoomStatus { waiting, active, ended }

class HikeRoomRoutePoint {
  const HikeRoomRoutePoint(this.latitude, this.longitude);

  final double latitude;
  final double longitude;

  Map<String, double> toMap() => <String, double>{
    'lat': latitude,
    'lon': longitude,
  };
}

class HikeRoom {
  const HikeRoom({
    required this.id,
    required this.code,
    required this.mountainName,
    required this.guideId,
    required this.guideName,
    required this.status,
    required this.mountainLatitude,
    required this.mountainLongitude,
    required this.routeName,
    required this.jumpOffLabel,
    required this.routePoints,
    this.mountainPlaceId = '',
    this.routeAssetPath = '',
  });

  final String id;
  final String code;
  final String mountainName;
  final String guideId;
  final String guideName;
  final HikeRoomStatus status;
  final double mountainLatitude;
  final double mountainLongitude;
  final String mountainPlaceId;
  final String routeName;
  final String jumpOffLabel;
  final String routeAssetPath;
  final List<HikeRoomRoutePoint> routePoints;

  factory HikeRoom.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) {
    final data = snapshot.data() ?? <String, dynamic>{};
    final rawStatus = data['status']?.toString() ?? 'waiting';
    return HikeRoom(
      id: snapshot.id,
      code: data['roomCode']?.toString() ?? '',
      mountainName: data['mountainName']?.toString() ?? 'Unnamed hike',
      guideId: data['guideId']?.toString() ?? '',
      guideName: data['guideName']?.toString() ?? 'Tour Guide',
      status: HikeRoomStatus.values.firstWhere(
        (status) => status.name == rawStatus,
        orElse: () => HikeRoomStatus.waiting,
      ),
      mountainLatitude: (data['mountainLatitude'] as num?)?.toDouble() ?? 0,
      mountainLongitude: (data['mountainLongitude'] as num?)?.toDouble() ?? 0,
      mountainPlaceId: data['mountainPlaceId']?.toString() ?? '',
      routeName: data['routeName']?.toString() ?? 'Shared trail route',
      jumpOffLabel: data['jumpOffLabel']?.toString() ?? '',
      routeAssetPath: data['routeAssetPath']?.toString() ?? '',
      routePoints: _decodeRoutePoints(data['routePoints']),
    );
  }

  static List<HikeRoomRoutePoint> _decodeRoutePoints(dynamic raw) {
    if (raw is! List) return const <HikeRoomRoutePoint>[];
    final points = <HikeRoomRoutePoint>[];
    for (final item in raw) {
      if (item is GeoPoint) {
        points.add(HikeRoomRoutePoint(item.latitude, item.longitude));
      } else if (item is Map) {
        final lat = (item['lat'] as num?)?.toDouble();
        final lon = (item['lon'] as num?)?.toDouble();
        if (lat != null && lon != null) {
          points.add(HikeRoomRoutePoint(lat, lon));
        }
      }
    }
    return points;
  }
}

class HikeRoomParticipant {
  const HikeRoomParticipant({
    required this.userId,
    required this.name,
    required this.role,
    required this.deviceStatus,
    required this.activityStatus,
    this.latitude,
    this.longitude,
    this.lastLocationAt,
    this.stopReason,
    this.stoppedAt,
    this.stopAcknowledgedBy,
    this.stopAcknowledgedAt,
    this.policyAcceptedAt,
  });

  final String userId;
  final String name;
  final String role;
  final String deviceStatus;
  final String activityStatus;

  // Last location reported by this participant's device.
  final double? latitude;
  final double? longitude;

  // When the location was last successfully recorded in Firestore.
  final DateTime? lastLocationAt;

  // Set when this hiker used "I Can't Continue" to stop partway through an
  // active hike (see HikeRoomService.stopHiking) — only present on
  // participants streamed via watchStoppedParticipants.
  final String? stopReason;
  final DateTime? stoppedAt;
  final String? stopAcknowledgedBy;
  final DateTime? stopAcknowledgedAt;

  // Set when the hiker ticked the Terms & Conditions checkbox under the
  // room's Tour Guide Policy — required before START HIKING is enabled.
  final DateTime? policyAcceptedAt;

  bool get hasLocation =>
      latitude != null && longitude != null;

  bool get stopAcknowledged => stopAcknowledgedBy != null;

  factory HikeRoomParticipant.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) {
    final data = snapshot.data() ?? <String, dynamic>{};

    DateTime? asDate(dynamic value) =>
        value is Timestamp ? value.toDate() : null;

    return HikeRoomParticipant(
      userId: snapshot.id,
      name: data['name']?.toString() ?? 'Hiker',
      role: data['role']?.toString() ?? 'hiker',
      deviceStatus: data['deviceStatus']?.toString() ?? 'not_connected',
      activityStatus: data['activityStatus']?.toString() ?? 'in_room',
      latitude: (data['latitude'] as num?)?.toDouble(),
      longitude: (data['longitude'] as num?)?.toDouble(),
      lastLocationAt: asDate(data['lastLocationAt']),
      stopReason: data['stopReason']?.toString(),
      stoppedAt: asDate(data['stoppedAt']),
      stopAcknowledgedBy: data['stopAcknowledgedBy']?.toString(),
      stopAcknowledgedAt: asDate(data['stopAcknowledgedAt']),
      policyAcceptedAt: asDate(data['policyAcceptedAt']),
    );
  }
}

class RoomSosEvent {
  const RoomSosEvent({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.latitude,
    required this.longitude,
    required this.status,
    required this.createdAt,
    this.reason,
  });

  final String id;
  final String senderId;
  final String senderName;
  final double latitude;
  final double longitude;
  final String status;
  final DateTime? createdAt;

  // Why the hiker sent this SOS — "Lost", "Accident", "Others" or
  // "Others: <note>" (see showSosReasonPicker). Null on SOS events sent
  // before reasons existed.
  final String? reason;

  factory RoomSosEvent.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) {
    final data = snapshot.data() ?? <String, dynamic>{};
    final timestamp = data['createdAt'];
    return RoomSosEvent(
      id: snapshot.id,
      senderId: data['senderId']?.toString() ?? '',
      senderName: data['senderName']?.toString() ?? 'Hiker',
      latitude: (data['latitude'] as num?)?.toDouble() ?? 0,
      longitude: (data['longitude'] as num?)?.toDouble() ?? 0,
      status: data['status']?.toString() ?? 'sent',
      createdAt: timestamp is Timestamp ? timestamp.toDate() : null,
      reason: data['reason']?.toString(),
    );
  }
}

class HikeRoomService {
  HikeRoomService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _firestore = firestore ?? FirebaseFirestore.instance,
       _functions = functions ?? FirebaseFunctions.instance;

  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;
  final Random _random = Random.secure();

  // Instant local guard so the UI never suggests spam-tapping SOS is fine —
  // the real enforcement is server-side in the sendSosEvent Cloud Function,
  // this is just fast feedback before that round trip even starts.
  static const _sosCooldown = Duration(seconds: 30);
  DateTime? _lastSosAt;

  User get _user {
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError('You must be signed in.');
    }
    return user;
  }

  DocumentReference<Map<String, dynamic>> _userRef(String userId) =>
      _firestore.collection('users').doc(userId);

  DocumentReference<Map<String, dynamic>> _roomRef(String roomId) =>
      _firestore.collection('hike_rooms').doc(roomId);

  Future<Map<String, dynamic>> getCurrentUserProfile() async {
    final snapshot = await _userRef(_user.uid).get();
    return snapshot.data() ?? <String, dynamic>{};
  }

  String accountTypeFromProfile(Map<String, dynamic> profile) {
    final rawValue =
        profile['accountType']?.toString() ??
        profile['role']?.toString() ??
        'hiker';
    final normalized = rawValue.trim().toLowerCase().replaceAll(
      RegExp(r'[\s-]+'),
      '_',
    );
    if (normalized == 'tourguide' || normalized == 'guide') {
      return 'tour_guide';
    }
    return normalized;
  }

  Future<HikeRoom?> getActiveRoom() async {
    final profile = await getCurrentUserProfile();
    final roomId = profile['activeHikeRoomId']?.toString() ?? '';
    if (roomId.isEmpty) return null;
    final snapshot = await _roomRef(roomId).get();
    if (!snapshot.exists) {
      await _userRef(
        _user.uid,
      ).update({'activeHikeRoomId': FieldValue.delete()});
      return null;
    }
    final room = HikeRoom.fromSnapshot(snapshot);
    if (room.status == HikeRoomStatus.ended) {
      await _userRef(
        _user.uid,
      ).update({'activeHikeRoomId': FieldValue.delete()});
      return null;
    }
    return room;
  }

  Stream<HikeRoom?> watchRoom(String roomId) {
    return _roomRef(roomId).snapshots().map(
      (snapshot) => snapshot.exists ? HikeRoom.fromSnapshot(snapshot) : null,
    );
  }

  // The signed-in hiker's own participant doc — used to show/hide the "I
  // Can't Continue" button and, once used, their own stop reason.
  Stream<HikeRoomParticipant?> watchCurrentParticipant(String roomId) {
    return _roomRef(roomId)
        .collection('participants')
        .doc(_user.uid)
        .snapshots()
        .map(
          (snapshot) =>
              snapshot.exists ? HikeRoomParticipant.fromSnapshot(snapshot) : null,
        );
  }

  Stream<String> watchCurrentMembership(String roomId) {
    return _roomRef(roomId)
        .collection('participants')
        .doc(_user.uid)
        .snapshots()
        .map(
          (snapshot) => snapshot.exists
              ? (snapshot.data()?['membershipStatus']?.toString() ?? 'active')
              : 'removed',
        );
  }

  // 'stopped' participants stay included (not just 'active') — someone who
  // used "I Can't Continue" mid-hike may still be descending alone, so the
  // guide needs to keep seeing their live location here, not just in the
  // one-time stop-reason alert (see watchStoppedParticipants).
  Stream<List<HikeRoomParticipant>> watchParticipants(String roomId) {
    const visibleStatuses = {'active', 'stopped'};
    return _roomRef(roomId)
        .collection('participants')
        .orderBy('joinedAt')
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .where(
                (doc) => visibleStatuses.contains(
                  doc.data()['membershipStatus']?.toString() ?? 'active',
                ),
              )
              .map(HikeRoomParticipant.fromSnapshot)
              .toList(growable: false),
        );
  }

  // Surfaces hikers who stopped partway through an active hike as a
  // dedicated, attention-grabbing list (same treatment as SOS events) so
  // the guide doesn't have to notice a status change buried in the regular
  // participant list.
  Stream<List<HikeRoomParticipant>> watchStoppedParticipants(String roomId) {
    return _roomRef(roomId)
        .collection('participants')
        .where('membershipStatus', isEqualTo: 'stopped')
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(HikeRoomParticipant.fromSnapshot)
              .toList(growable: false),
        );
  }

  Stream<List<RoomSosEvent>> watchSosEvents(String roomId) {
    return _roomRef(roomId)
        .collection('sos_events')
        .orderBy('createdAt', descending: true)
        .limit(50)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map(RoomSosEvent.fromSnapshot)
              .toList(growable: false),
        );
  }

  Future<HikeRoom> createRoom({
    required String mountainName,
    required String barangayId,
    required String barangayName,
    required String mountainPlaceId,
    required double mountainLatitude,
    required double mountainLongitude,
    required String routeName,
    required String jumpOffLabel,
    required String routeAssetPath,
    required List<HikeRoomRoutePoint> routePoints,
  }) async {
    final user = _user;
    final profile = await _roomCreationStep(
      'reading your profile',
      getCurrentUserProfile,
    );
    if (accountTypeFromProfile(profile) != 'tour_guide') {
      throw StateError('Only Tour Guide accounts can create rooms.');
    }
    if ((profile['activeHikeRoomId']?.toString() ?? '').isNotEmpty) {
      throw StateError('Close or leave your current room first.');
    }

    final cleanMountain = mountainName.trim();
    if (cleanMountain.isEmpty) {
      throw ArgumentError('Enter the mountain or hike name.');
    }
    if (barangayId.trim().isEmpty || barangayName.trim().isEmpty) {
      throw ArgumentError('Choose the barangay for this hike room.');
    }
    if (routePoints.length < 2) {
      throw ArgumentError(
        'Select a mapped trail route before creating a room.',
      );
    }
    final code = await _roomCreationStep(
      'checking the room code',
      _generateUniqueCode,
    );
    final roomRef = _firestore.collection('hike_rooms').doc();
    final guideName = displayName(profile);
    final batch = _firestore.batch();
    batch.set(roomRef, {
      'roomCode': code,
      'mountainName': cleanMountain,
      'barangayId': barangayId,
      // Sent exactly as stored in barangays/{id}: the create rule compares
      // it to that document's `name` byte-for-byte, so trimming here would
      // deny any barangay whose stored name has stray spaces.
      'barangayName': barangayName,
      'mountainPlaceId': mountainPlaceId,
      'mountainLatitude': mountainLatitude,
      'mountainLongitude': mountainLongitude,
      'routeName': routeName.trim().isEmpty
          ? 'Shared trail route'
          : routeName.trim(),
      'jumpOffLabel': jumpOffLabel,
      'routeAssetPath': routeAssetPath,
      'routePoints': routePoints.map((point) => point.toMap()).toList(),
      'guideId': user.uid,
      'guideName': guideName,
      'status': HikeRoomStatus.waiting.name,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    batch.set(roomRef.collection('participants').doc(user.uid), {
      'userId': user.uid,
      'name': guideName,
      'role': 'tour_guide',
      'deviceStatus': 'not_connected',
      'membershipStatus': 'active',
      'activityStatus': 'in_room',
      'joinedAt': FieldValue.serverTimestamp(),
    });
    batch.update(_userRef(user.uid), {'activeHikeRoomId': roomRef.id});
    try {
      await batch.commit();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      // Keep the failure actionable. Room creation depends on the published
      // Firestore rules permitting the room, guide participant, and profile
      // pointer writes as one batch.
      throw StateError(
        'Firestore denied saving the room (barangay "$barangayName", '
        '${await _authSummary()}). Check that the selected barangay is '
        'active in the Barangay Directory.',
      );
    }
    final snapshot = await _roomCreationStep(
      'opening the new room',
      roomRef.get,
    );
    return HikeRoom.fromSnapshot(snapshot);
  }

  /// Runs one Firestore step of room creation and, if it is denied, says
  /// which step and which account state caused it instead of the bare
  /// "[cloud_firestore/permission-denied]" message.
  Future<T> _roomCreationStep<T>(
    String step,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      throw StateError(
        'Room creation was denied while $step (${await _authSummary()}).',
      );
    }
  }

  Future<String> _authSummary() async {
    try {
      final token = await _user.getIdTokenResult(true);
      final claims = token.claims ?? const <String, dynamic>{};
      final role = claims['adminRole'] ?? 'none';
      return 'admin claim: ${claims['admin'] ?? false}, admin role: $role';
    } catch (_) {
      return 'could not read sign-in token';
    }
  }

  Future<HikeRoom> joinRoom(String code) async {
    final user = _user;
    final Map<String, dynamic> profile;
    try {
      profile = await getCurrentUserProfile();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      throw StateError(
        'Could not read your profile (permission denied on users/'
        '${user.uid}).',
      );
    }
    final accountType = accountTypeFromProfile(profile);
    if (accountType != 'hiker') {
      // Name the type actually stored, so a "hiker" who sees this can tell
      // whether the profile is wrong (e.g. an approved guide application)
      // or a different account is signed in.
      throw StateError(
        'Only Hiker accounts can join a guide room. The signed-in account '
        '(${user.email ?? user.uid}) is set up as "$accountType".',
      );
    }
    if ((profile['activeHikeRoomId']?.toString() ?? '').isNotEmpty) {
      throw StateError('Leave your current room first.');
    }
    // Same check firestore.rules (userHasSafetyDetails) applies to the
    // participant write — fail here with a readable reason instead of a raw
    // permission-denied from the batch.
    final missingSafety = [
      'contactNumber',
      'emergencyContactName',
      'emergencyContactPhone',
    ].where((field) => (profile[field]?.toString().trim() ?? '').isEmpty);
    if (missingSafety.isNotEmpty) {
      throw StateError(
        'Add your contact number and emergency contact in Profile before '
        'joining a room.',
      );
    }
    final cleanCode = code.replaceAll(RegExp(r'\D'), '');
    if (cleanCode.length != 6) {
      throw ArgumentError('Enter the 6-digit room code.');
    }
    final QuerySnapshot<Map<String, dynamic>> query;
    try {
      query = await _firestore
          .collection('hike_rooms')
          .where('roomCode', isEqualTo: cleanCode)
          .limit(1)
          .get();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      throw StateError(
        'This account is not allowed to look up hike rooms '
        '(permission denied on room lookup).',
      );
    }
    if (query.docs.isEmpty) throw StateError('Room code not found.');
    final room = HikeRoom.fromSnapshot(query.docs.first);
    if (room.status != HikeRoomStatus.waiting) {
      throw StateError('This room is no longer accepting hikers.');
    }
    // firestore.rules freezes a record the guide marked 'removed', so a
    // kicked hiker can't rejoin — say so plainly instead of failing the
    // batch with a permission error.
    final DocumentSnapshot<Map<String, dynamic>> existing;
    try {
      existing = await _roomRef(
        room.id,
      ).collection('participants').doc(user.uid).get();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      throw StateError(
        'Could not check your membership in this room (permission denied '
        'on the participant read).',
      );
    }
    if (existing.data()?['membershipStatus']?.toString() == 'removed') {
      throw StateError(
        'You were removed from this room by the Tour Guide and cannot '
        'rejoin it.',
      );
    }
    final batch = _firestore.batch();
    batch.set(_roomRef(room.id).collection('participants').doc(user.uid), {
      'userId': user.uid,
      'name': displayName(profile),
      'role': 'hiker',
      'deviceStatus': 'not_connected',
      'membershipStatus': 'active',
      'activityStatus': 'in_room',
      'joinedAt': FieldValue.serverTimestamp(),
    });
    batch.update(_userRef(user.uid), {'activeHikeRoomId': room.id});
    batch.update(_roomRef(room.id), {
      'updatedAt': FieldValue.serverTimestamp(),
    });
    try {
      await batch.commit();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') rethrow;
      throw StateError(
        'Could not join the room (permission denied while saving your '
        'membership). Re-save your contact number and emergency contact '
        'in Profile, then try again.',
      );
    }
    return room;
  }

  Future<void> startRoom(String roomId) => _setRoomStatus(
    roomId,
    HikeRoomStatus.active,
    timestampField: 'startedAt',
  );

  // Error codes that mean the request (or its reply) was lost on the way —
  // a dropped mobile connection or a busy/cold Cloud Run instance (HTTP
  // 503, shown to the guide as a bare "UNAVAILABLE"). endHikeRoom is safe to
  // re-run, so these are retried instead of surfaced.
  static const Set<String> _retryableFunctionCodes = {
    'unavailable',
    'internal',
    'deadline-exceeded',
    'unknown',
    'aborted',
  };

  Future<void> endRoom(String roomId) async {
    const maxAttempts = 3;
    final callable = _functions.httpsCallable(
      'endHikeRoom',
      options: HttpsCallableOptions(timeout: const Duration(seconds: 30)),
    );
    for (var attempt = 1; ; attempt++) {
      try {
        await callable.call({'roomId': roomId});
        return;
      } on FirebaseFunctionsException catch (error) {
        debugPrint(
          'endHikeRoom attempt $attempt failed: code=${error.code} '
          'message=${error.message} details=${error.details}',
        );
        // The server may have finished ending the room even though its reply
        // never reached this phone — if so, that's a success.
        if (await _roomHasEnded(roomId)) return;
        final retryable = _retryableFunctionCodes.contains(error.code);
        if (!retryable) {
          throw StateError(error.message ?? 'Could not end the hike room.');
        }
        if (attempt >= maxAttempts) {
          throw StateError(
            'Could not reach the server to end the room. Check your '
            'internet connection and tap End Hike Room again. '
            '(${error.code})',
          );
        }
        await Future<void>.delayed(Duration(seconds: attempt * 2));
      }
    }
  }

  Future<bool> _roomHasEnded(String roomId) async {
    try {
      final snapshot = await _roomRef(
        roomId,
      ).get(const GetOptions(source: Source.server));
      return !snapshot.exists ||
          HikeRoom.fromSnapshot(snapshot).status == HikeRoomStatus.ended;
    } catch (_) {
      return false;
    }
  }

  // Sent every ~60s by the guide's device while a room is active and the
  // app is in the foreground. closeAbandonedHikeRooms (functions/
  // hikeRoomMaintenance.js) auto-ends any room whose guide has gone quiet
  // for too long — covering a killed/crashed app that never gets to call
  // endRoom, on top of the explicit PopScope-driven end-on-leave in
  // HikeRoomScreen.
  Future<void> sendGuideHeartbeat(String roomId) async {
    await _roomRef(roomId).update({
      'guideLastActiveAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> _setRoomStatus(
    String roomId,
    HikeRoomStatus status, {
    required String timestampField,
  }) async {
    final room = HikeRoom.fromSnapshot(await _roomRef(roomId).get());
    if (room.guideId != _user.uid) {
      throw StateError('Only the room guide can change the hike status.');
    }
    await _roomRef(roomId).update({
      'status': status.name,
      timestampField: FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      if (status == HikeRoomStatus.active)
        'guideLastActiveAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> leaveRoom(String roomId) async {
    final room = HikeRoom.fromSnapshot(await _roomRef(roomId).get());
    if (room.guideId == _user.uid) {
      throw StateError('The guide must end the room instead of leaving it.');
    }
    final batch = _firestore.batch();
    batch.update(_roomRef(roomId).collection('participants').doc(_user.uid), {
      'membershipStatus': 'left',
      'leftAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    batch.update(_userRef(_user.uid), {
      'activeHikeRoomId': FieldValue.delete(),
    });
    batch.update(_roomRef(roomId), {'updatedAt': FieldValue.serverTimestamp()});
    await batch.commit();
  }

  Future<void> kickParticipant(String roomId, String participantId) async {
    final room = HikeRoom.fromSnapshot(await _roomRef(roomId).get());
    if (room.guideId != _user.uid) {
      throw StateError('Only the Tour Guide can remove participants.');
    }
    if (participantId == room.guideId) {
      throw StateError('The Tour Guide cannot be removed from the room.');
    }
    final participantRef = _roomRef(
      roomId,
    ).collection('participants').doc(participantId);
    final participant = await participantRef.get();
    if (!participant.exists ||
        !const {'active', 'stopped'}.contains(
          participant.data()?['membershipStatus']?.toString() ?? 'active',
        )) {
      throw StateError('This participant is no longer in the room.');
    }
    final batch = _firestore.batch();
    batch.update(participantRef, {
      'membershipStatus': 'removed',
      'removedBy': _user.uid,
      'removedAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    batch.update(_userRef(participantId), {
      'activeHikeRoomId': FieldValue.delete(),
    });
    batch.update(_roomRef(roomId), {'updatedAt': FieldValue.serverTimestamp()});
    await batch.commit();
  }

  Future<void> setCurrentParticipantHiking(
    String roomId, {
    required bool isHiking,
  }) async {
    final participantRef = _roomRef(
      roomId,
    ).collection('participants').doc(_user.uid);
    final participant = await participantRef.get();
    if (!participant.exists ||
        (participant.data()?['membershipStatus']?.toString() ?? 'active') !=
            'active') {
      throw StateError('You are not an active participant in this room.');
    }
    await participantRef.update({
      'activityStatus': isHiking ? 'hiking' : 'in_room',
      isHiking ? 'hikingStartedAt' : 'returnedToRoomAt':
          FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> updateCurrentParticipantLocation(
    String roomId, {
      required double latitude,
      required double longitude,
      }
    ) async {
    if (latitude < -90 || latitude > 90) {
      throw ArgumentError('Invalid latitude.');
    }

    if (longitude < -180 || longitude > 180) {
      throw ArgumentError('Invalid longitude.');
    }

    final participantRef = _roomRef(
      roomId,
    ).collection('participants').doc(_user.uid);

    final participant = await participantRef.get();

    if (!participant.exists ||
        (participant.data()?['membershipStatus']?.toString() ?? 'active') !=
            'active') {
      throw StateError('You are not an active participant in this room.');
    }

    await participantRef.update({
      'latitude': latitude,
      'longitude': longitude,
      'lastLocationAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Records (or withdraws) the hiker's agreement to the room's Tour Guide
  /// Policy terms. Kept on their own participant doc so it survives leaving
  /// and reopening the Hike Room screen, and so there's a timestamped record
  /// of when they agreed.
  Future<void> setPolicyAccepted(String roomId, {required bool accepted}) {
    return _roomRef(roomId).collection('participants').doc(_user.uid).update({
      'policyAcceptedAt': accepted
          ? FieldValue.serverTimestamp()
          : FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> updateCurrentParticipantDeviceStatus(
    String roomId, {
    required String deviceStatus,
    required String deviceId,
    String? deviceName,
  }) async {
    await _functions.httpsCallable('updateParticipantBluetoothStatus').call({
      'roomId': roomId,
      'deviceId': deviceId,
      'deviceStatus': deviceStatus,
      'deviceName': deviceName,
    });
  }

  /// Writes the SOS event via the sendSosEvent Cloud Function rather than
  /// straight to Firestore — that function re-checks room/participant
  /// status server-side (a client can't be trusted to self-report those)
  /// and enforces a per-user cooldown, so a compromised or modified client
  /// can't bypass either check the way a direct `.add()` could.
  Future<void> sendSos({
    required String roomId,
    required double latitude,
    required double longitude,
    required String reason,
    String transport = 'internet',
  }) async {
    final now = DateTime.now();
    final lastSent = _lastSosAt;
    if (lastSent != null && now.difference(lastSent) < _sosCooldown) {
      final waitSeconds =
          (_sosCooldown - now.difference(lastSent)).inSeconds + 1;
      throw StateError('Please wait ${waitSeconds}s before sending another SOS.');
    }

    try {
      await _functions.httpsCallable('sendSosEvent').call<void>({
        'roomId': roomId,
        'latitude': latitude,
        'longitude': longitude,
        'reason': reason,
        'transport': transport,
      });
      _lastSosAt = now;
    } on FirebaseFunctionsException catch (error) {
      throw StateError(error.message ?? 'Unable to send SOS. Try again.');
    }
  }

  Future<void> acknowledgeSos(String roomId, String eventId) async {
    final room = HikeRoom.fromSnapshot(await _roomRef(roomId).get());
    if (room.guideId != _user.uid) {
      throw StateError('Only the Tour Guide can acknowledge an SOS.');
    }
    await _roomRef(roomId).collection('sos_events').doc(eventId).update({
      'status': 'acknowledged',
      'acknowledgedBy': _user.uid,
      'acknowledgedAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  // For a hiker who can't continue partway through an active hike — not an
  // emergency (that's sendSos), just "I'm stopping here." Takes effect
  // immediately on the hiker's own participant doc; it does not wait on the
  // guide's acknowledgment, so a guide who is slow to notice (or also out of
  // signal) never traps the hiker in limbo. They stay a visible participant
  // (see watchParticipants) rather than being removed — SOS and location
  // sharing both keep working in case they need help while heading back
  // down alone. notifyGuideOfStoppedHiker (functions/hikeRoomMaintenance.js)
  // delivers the alert to the guide, since a hiker can't write directly into
  // the guide's own notifications collection under firestore.rules.
  Future<void> stopHiking(String roomId, {required String reason}) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw ArgumentError('A reason is required.');
    }
    await _roomRef(roomId).collection('participants').doc(_user.uid).update({
      'membershipStatus': 'stopped',
      'stopReason': trimmedReason,
      'stoppedAt': FieldValue.serverTimestamp(),
      // A hiker can start hiking again and end again — the guide's earlier
      // acknowledgment must not carry over onto this new message.
      'stopAcknowledgedBy': FieldValue.delete(),
      'stopAcknowledgedAt': FieldValue.delete(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> acknowledgeStop(String roomId, String participantId) async {
    final room = HikeRoom.fromSnapshot(await _roomRef(roomId).get());
    if (room.guideId != _user.uid) {
      throw StateError('Only the Tour Guide can acknowledge this.');
    }
    await _roomRef(
      roomId,
    ).collection('participants').doc(participantId).update({
      'stopAcknowledgedBy': _user.uid,
      'stopAcknowledgedAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<String> _generateUniqueCode() async {
    for (var attempt = 0; attempt < 8; attempt++) {
      final code = (100000 + _random.nextInt(900000)).toString();
      final existing = await _firestore
          .collection('hike_rooms')
          .where('roomCode', isEqualTo: code)
          .limit(1)
          .get();
      if (existing.docs.isEmpty) return code;
    }
    throw StateError('Unable to generate a room code. Try again.');
  }

  /// Public so callers that already have a profile Map (e.g. the room
  /// screen, when sending an offline SOS) can resolve the same display
  /// name used everywhere else, instead of re-deriving their own copy.
  String displayName(Map<String, dynamic> profile) {
    final fullName = profile['fullName']?.toString().trim() ?? '';
    if (fullName.isNotEmpty) return fullName;
    final displayName = _user.displayName?.trim() ?? '';
    if (displayName.isNotEmpty) return displayName;
    return _user.email?.split('@').first ?? 'Hiker';
  }
}
