import 'package:clock/clock.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../friends/domain/friends.dart' show newChallengeCode, normalizeCode;
import '../friends/friends_backend.dart' show FriendsFailure;
import '../../core/geohash.dart';
import 'domain/club.dart';
import 'domain/club_challenge.dart';

/// Clubs in Cloud Firestore. Text only: no photos, no Firebase Storage.
///
/// Layout (see firestore.rules for who may read and write what):
///   clubs/{id}                      {name, about, kind, ownerUid, ownerName, createdAt}
///   clubs/{id}/members/{uid}        {name, joinedAt}
///   clubs/{id}/banned/{uid}         people the owner removed
///   clubs/{id}/messages/{msg}       {uid, name, text, at, expireAt}
///   clubs/{id}/challenges/{c}       ClubChallenge, set by the club admin
///   clubs/{id}/challenges/{c}/results/{uid}  {name, timeMs, distanceM, at}: best finish
///   clubs/{id}/challenges/{c}/rsvp/{uid}     {name, status, at}: group run answers
///   clubs/{id}.admins / .adminsOnlyChat      admin controls, set by the owner
///   users/{uid}/clubs/{id}          {name, kind}: the clubs this user is in
///
/// Messages carry expireAt (24 hours after sending). The app only shows the
/// last 24 hours, and a Firestore TTL policy on expireAt deletes them.
class ClubsBackend {
  ClubsBackend(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _clubs => _db.collection('clubs');

  /// clubCodes/{code} → {clubId}: invite codes, looked up one at a time.
  CollectionReference<Map<String, dynamic>> get _codes => _db.collection('clubCodes');
  CollectionReference<Map<String, dynamic>> _members(String club) => _clubs.doc(club).collection('members');
  CollectionReference<Map<String, dynamic>> _messages(String club) => _clubs.doc(club).collection('messages');
  CollectionReference<Map<String, dynamic>> _mine(String uid) => _db.collection('users').doc(uid).collection('clubs');

  /// Newest clubs first, for browsing.
  Stream<List<Club>> discover({int limit = 60}) => _clubs
      .orderBy('createdAt', descending: true)
      .limit(limit)
      .snapshots()
      .map((s) => [for (final d in s.docs) Club.fromJson(d.id, d.data())]);

  /// Clubs within about 40 km of (lat, lng), nearest first.
  Stream<List<Club>> nearby(double lat, double lng) =>
      _clubs.where('g4', whereIn: geohashNeighbours(lat, lng).toList()).limit(100).snapshots().map((s) {
        final list = [for (final d in s.docs) Club.fromJson(d.id, d.data())];
        double away(Club c) => c.location == null ? 1e9 : distanceBetween((lat, lng), c.location!);
        list.sort((a, b) => away(a).compareTo(away(b)));
        return list;
      });

  /// Ids of the clubs [uid] is in.
  Stream<Set<String>> myClubIds(String uid) => _mine(uid).snapshots().map((s) => {for (final d in s.docs) d.id});

  Stream<Club?> watchClub(String id) => _clubs.doc(id).snapshots().map((d) {
    final data = d.data();
    return data == null ? null : Club.fromJson(d.id, data);
  });

  Future<Club> create({
    required String uid,
    required String myName,
    required String name,
    required String about,
    required ClubKind kind,
    (double, double)? location,
    String area = '',
  }) async {
    final problem = clubProblem(name, about);
    if (containsLink(area)) throw const FriendsFailure('Links are not allowed in clubs.');
    if (problem != null) throw FriendsFailure(problem);
    final ref = _clubs.doc();
    final club = {
      'name': name.trim(),
      'about': about.trim(),
      'kind': kind.name,
      'ownerUid': uid,
      'ownerName': myName,
      'createdAt': FieldValue.serverTimestamp(),
      // Rounded to about 100 m: enough to find nearby clubs, not a doorstep.
      if (location != null) ...{
        'lat': (location.$1 * 1000).round() / 1000,
        'lng': (location.$2 * 1000).round() / 1000,
        'g4': geohash(location.$1, location.$2),
        'area': area.trim(),
      },
    };
    await ref.set(club);
    await join(ref.id, uid: uid, myName: myName, clubName: name.trim(), kind: kind);
    String? code;
    try {
      code = await inviteCode(ref.id);
    } catch (_) {}
    return Club(
      id: ref.id,
      name: name.trim(),
      about: about.trim(),
      kind: kind,
      ownerUid: uid,
      ownerName: myName,
      code: code,
      location: location,
      area: area.trim(),
    );
  }

  /// The club's invite code, made the first time (admin only).
  Future<String> inviteCode(String club) async {
    final existing = (await _clubs.doc(club).get()).data()?['code'];
    if (existing is String) return existing;
    var code = newChallengeCode();
    for (var i = 0; i < 5 && (await _codes.doc(code).get()).exists; i++) {
      code = newChallengeCode();
    }
    final b = _db.batch()
      ..set(_codes.doc(code), {'clubId': club})
      ..update(_clubs.doc(club), {'code': code});
    await b.commit();
    return code;
  }

  /// The club with this invite code.
  Future<Club> findByCode(String typed) async {
    final code = normalizeCode(typed);
    if (code.length != 6) throw const FriendsFailure('Club codes have 6 letters and numbers.');
    final id = (await _codes.doc(code).get()).data()?['clubId'];
    final data = id is String ? (await _clubs.doc(id).get()).data() : null;
    if (id is! String || data == null) throw const FriendsFailure('No club has that code. Check it and try again.');
    return Club.fromJson(id, data);
  }

  Future<void> join(
    String club, {
    required String uid,
    required String myName,
    required String clubName,
    required ClubKind kind,
  }) async {
    if ((await _clubs.doc(club).collection('banned').doc(uid).get()).exists) {
      throw const FriendsFailure("You can't join this club.");
    }
    final b = _db.batch()
      ..set(_members(club).doc(uid), {'name': myName, 'joinedAt': FieldValue.serverTimestamp()})
      ..set(_mine(uid).doc(club), {'name': clubName, 'kind': kind.name});
    await b.commit();
  }

  Future<void> leave(String club, String uid) async {
    final b = _db.batch()
      ..delete(_members(club).doc(uid))
      ..delete(_mine(uid).doc(club));
    await b.commit();
  }

  /// An admin removes [uid] from the club; they can't join it again.
  Future<void> removeMember(String club, String uid) async {
    final b = _db.batch()
      ..set(_clubs.doc(club).collection('banned').doc(uid), {'at': FieldValue.serverTimestamp()})
      ..delete(_members(club).doc(uid));
    await b.commit();
    // Only the owner may change the admin list; for others this is a no-op.
    try {
      await _clubs.doc(club).update({
        'admins': FieldValue.arrayRemove([uid]),
      });
    } catch (_) {}
  }

  /// The owner makes [uid] an admin, or takes it back.
  Future<void> setAdmin(String club, String uid, bool admin) => _clubs.doc(club).update({
    'admins': admin ? FieldValue.arrayUnion([uid]) : FieldValue.arrayRemove([uid]),
  });

  /// The owner lets only admins send messages, or everyone again.
  Future<void> setAdminsOnlyChat(String club, bool on) => _clubs.doc(club).update({'adminsOnlyChat': on});

  /// The owner closes the club for everyone.
  Future<void> deleteClub(String club, String uid) async {
    // Challenges with their answers and results first (while still a member).
    for (final ch in (await _challenges(club).get()).docs) {
      for (final sub in const ['rsvp', 'results']) {
        for (final d in (await ch.reference.collection(sub).get()).docs) {
          await d.reference.delete();
        }
      }
      await ch.reference.delete();
    }
    for (final m in (await _messages(club).get()).docs) {
      await m.reference.delete();
    }
    for (final m in (await _members(club).get()).docs) {
      await m.reference.delete();
    }
    await _mine(uid).doc(club).delete();
    final code = (await _clubs.doc(club).get()).data()?['code'];
    if (code is String) await _codes.doc(code).delete();
    await _clubs.doc(club).delete();
  }

  /// Members' names, by uid.
  Stream<Map<String, String>> members(String club) =>
      _members(club).snapshots().map((s) => {for (final d in s.docs) d.id: d.data()['name'] as String? ?? 'Member'});

  /// The last 24 hours of chat, oldest first.
  Stream<List<ClubMessage>> messages(String club) {
    final since = clock.now().subtract(ClubMessage.lifetime);
    return _messages(club)
        .where('at', isGreaterThan: Timestamp.fromDate(since))
        .orderBy('at')
        .limitToLast(300)
        .snapshots()
        .map(
          (s) => [
            for (final d in s.docs)
              if (d.data()['at'] case final Timestamp at)
                ClubMessage(
                  id: d.id,
                  uid: d.data()['uid'] as String? ?? '',
                  name: d.data()['name'] as String? ?? 'Member',
                  text: d.data()['text'] as String? ?? '',
                  at: at.toDate(),
                  challengeId: d.data()['challengeId'] as String?,
                ),
          ],
        );
  }

  Future<void> send(String club, {required String uid, required String myName, required String text}) async {
    final problem = messageProblem(text);
    if (problem != null) throw FriendsFailure(problem);
    await _messages(club).add({
      'uid': uid,
      'name': myName,
      'text': text.trim(),
      'at': FieldValue.serverTimestamp(),
      'expireAt': Timestamp.fromDate(clock.now().add(ClubMessage.lifetime)),
    });
  }

  /// The sender, or the club owner, takes a message down.
  Future<void> deleteMessage(String club, String id) => _messages(club).doc(id).delete();

  /// Deletes chat older than a day that [uid] may delete: everything old in
  /// clubs they started, and their own old messages elsewhere. Run when the
  /// app opens, so old chat is removed from the server, not only hidden.
  Future<int> sweepExpired(String uid) async {
    final cutoff = Timestamp.fromDate(clock.now().subtract(ClubMessage.lifetime));
    var removed = 0;
    for (final c in (await _mine(uid).get()).docs) {
      final owner = (await _clubs.doc(c.id).get()).data()?['ownerUid'] == uid;
      final old = owner
          ? await _messages(c.id).where('at', isLessThan: cutoff).limit(400).get()
          : await _messages(c.id).where('uid', isEqualTo: uid).get();
      for (final m in old.docs) {
        final at = m.data()['at'];
        if (at is! Timestamp || at.compareTo(cutoff) >= 0) continue;
        await m.reference.delete();
        removed++;
      }
    }
    return removed;
  }

  Future<void> report({
    required String me,
    required String club,
    required ClubMessage message,
    required String reason,
  }) => _db.collection('reports').add({
    'by': me,
    'about': message.uid,
    'reason': 'Club $club, message ${message.id}: $reason. Text: ${message.text}'.characters500,
    'at': FieldValue.serverTimestamp(),
  });

  // ------------------------------------------------------- challenges

  CollectionReference<Map<String, dynamic>> _challenges(String club) => _clubs.doc(club).collection('challenges');

  /// The club's challenges, newest first.
  Stream<List<ClubChallenge>> challenges(String club) =>
      _challenges(club)
          .orderBy('startsAt', descending: true)
          .limit(30)
          .snapshots()
          .map((s) => [for (final d in s.docs) ?challengeFromJson(club, d.id, d.data())]);

  /// Only the club admin (who started the club) can do this; the rules check it.
  /// Creates the challenge and returns its id.
  Future<String> createChallenge(
    String club, {
    required String uid,
    required String title,
    required ActivityKind kind,
    required int distanceM,
    required DateTime startsAt,
    required DateTime endsAt,
    (double, double)? start,
    (double, double)? finish,
    List<(double, double)> plan = const [],
    String startName = '',
    bool groupRun = false,
    List<(double, double)> checkpoints = const [],
  }) async {
    if (checkpoints.length > ClubChallenge.maxCheckpoints) {
      throw const FriendsFailure('Use at most ${ClubChallenge.maxCheckpoints} checkpoints.');
    }
    if (plan.length > 200) throw const FriendsFailure('That route has too many points. Use fewer taps.');
    final t = title.trim();
    if (t.length < 3 || t.length > 60) throw const FriendsFailure('Give the challenge a name of 3 to 60 letters.');
    if (containsLink(t) || containsLink(startName)) throw const FriendsFailure('Links are not allowed in clubs.');
    if (distanceM < 500 || distanceM > 100000) throw const FriendsFailure('Pick a distance from 0.5 to 100 km.');
    if (!endsAt.isAfter(startsAt)) throw const FriendsFailure('The end must be after the start.');
    final doc = await _challenges(club).add({
      'title': t,
      'kind': kind.name,
      'distanceM': distanceM,
      'startsAt': Timestamp.fromDate(startsAt),
      'endsAt': Timestamp.fromDate(endsAt),
      if (start != null) 'start': GeoPoint(start.$1, start.$2),
      if (finish != null) 'finish': GeoPoint(finish.$1, finish.$2),
      if (plan.isNotEmpty) 'plan': [for (final (a, b) in plan) GeoPoint(a, b)],
      'startName': startName.trim(),
      if (groupRun) 'groupRun': true,
      if (checkpoints.isNotEmpty) 'checkpoints': [for (final (a, b) in checkpoints) GeoPoint(a, b)],
      'createdBy': uid,
      'createdAt': FieldValue.serverTimestamp(),
    });
    return doc.id;
  }

  /// Posts the card of challenge [id] to the club chat, with the buttons to
  /// accept it or pass.
  Future<void> postChallengeCard(
    String club, {
    required String uid,
    required String myName,
    required String id,
    required String text,
  }) async {
    await _messages(club).add({
      'uid': uid,
      'name': myName,
      'text': text.trim(),
      'challengeId': id,
      'at': FieldValue.serverTimestamp(),
      'expireAt': Timestamp.fromDate(clock.now().add(ClubMessage.lifetime)),
    });
  }

  Future<void> deleteChallenge(String club, String id) => _challenges(club).doc(id).delete();

  CollectionReference<Map<String, dynamic>> _rsvp(String club, String ch) =>
      _challenges(club).doc(ch).collection('rsvp');

  /// Who answered a group run, and how.
  Stream<List<Rsvp>> rsvps(String club, String ch) => _rsvp(club, ch).snapshots().map(
    (s) => [
      for (final d in s.docs)
        if (RsvpStatus.values.asNameMap()[d.data()['status']] case final st?)
          Rsvp(uid: d.id, name: d.data()['name'] as String? ?? 'Member', status: st),
    ],
  );

  /// This member's answer, or null.
  Future<RsvpStatus?> myRsvp(String club, String ch, String uid) async =>
      RsvpStatus.values.asNameMap()[(await _rsvp(club, ch).doc(uid).get()).data()?['status']];

  Future<void> setRsvp(
    String club,
    String ch, {
    required String uid,
    required String myName,
    required RsvpStatus status,
  }) => _rsvp(club, ch).doc(uid).set({'name': myName, 'status': status.name, 'at': FieldValue.serverTimestamp()});

  /// Fastest first.
  Stream<List<ChallengeResult>> results(String club, String challenge) =>
      _challenges(club)
          .doc(challenge)
          .collection('results')
          .orderBy('timeMs')
          .limit(100)
          .snapshots()
          .map(
            (s) => [
              for (final d in s.docs)
                ChallengeResult(
                  uid: d.id,
                  name: d.data()['name'] as String? ?? 'Member',
                  timeMs: (d.data()['timeMs'] as num?)?.toInt() ?? 0,
                  distanceM: (d.data()['distanceM'] as num?)?.toInt() ?? 0,
                ),
            ],
          );

  /// Saves a finish; only a faster time replaces an earlier one. Returns
  /// true if this is now the member's best.
  Future<bool> submitResult(
    ClubChallenge c, {
    required String uid,
    required String myName,
    required int timeMs,
    required int distanceM,
  }) async {
    if (distanceM < c.distanceM) throw const FriendsFailure('Finish the full distance to get on the board.');
    if (timeMs < c.kind.minMillis(distanceM)) {
      throw const FriendsFailure("That's faster than anyone can go, so it can't count.");
    }
    final ref = _challenges(c.clubId).doc(c.id).collection('results').doc(uid);
    final before = (await ref.get()).data()?['timeMs'];
    if (before is num && before <= timeMs) return false;
    await ref.set({'name': myName, 'timeMs': timeMs, 'distanceM': distanceM, 'at': FieldValue.serverTimestamp()});
    return true;
  }

  /// Removes [uid] from every club, with their messages; closes the clubs
  /// they own (account deletion).
  Future<void> deleteMe(String uid) async {
    for (final c in (await _mine(uid).get()).docs) {
      final club = (await _clubs.doc(c.id).get()).data();
      if (club != null && club['ownerUid'] == uid) {
        await deleteClub(c.id, uid);
        continue;
      }
      for (final m in (await _messages(c.id).where('uid', isEqualTo: uid).get()).docs) {
        await m.reference.delete();
      }
      // Their answers to challenges and their results carry their name.
      for (final ch in (await _challenges(c.id).get()).docs) {
        for (final sub in const ['rsvp', 'results']) {
          try {
            await ch.reference.collection(sub).doc(uid).delete();
          } catch (_) {}
        }
      }
      await leave(c.id, uid);
    }
  }
}

extension on String {
  String get characters500 => length <= 500 ? this : substring(0, 500);
}
