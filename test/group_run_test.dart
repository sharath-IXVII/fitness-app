import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:fitalarm/features/clubs/clubs_backend.dart';
import 'package:fitalarm/features/clubs/clubs_providers.dart' show clubReminderItems;
import 'package:fitalarm/features/clubs/domain/club.dart';
import 'package:fitalarm/features/clubs/domain/club_challenge.dart';
import 'package:fitalarm/features/clubs/domain/run_report.dart';
import 'package:fitalarm/features/clubs/group_run_screens.dart' show nextMorning;
import 'package:fitalarm/features/clubs/widgets/club_map.dart';
import 'package:flutter_test/flutter_test.dart';

ClubChallenge _run(String id, DateTime at, {bool group = true}) => ClubChallenge(
  id: id,
  clubId: 'c',
  title: 'Sunrise 5K',
  kind: ActivityKind.run,
  distanceM: 5000,
  startsAt: at,
  endsAt: at.add(ClubChallenge.groupRunWindow),
  startName: 'Lake gate',
  groupRun: group,
);

void main() {
  test('group run: post, answer, count who is coming', () async {
    final b = ClubsBackend(FakeFirebaseFirestore());
    final club = await b.create(uid: 'asha', myName: 'Asha', name: 'Lake Runners', about: '', kind: ClubKind.running);
    await b.join(club.id, uid: 'ravi', myName: 'Ravi', clubName: club.name, kind: club.kind);
    await b.join(club.id, uid: 'meena', myName: 'Meena', clubName: club.name, kind: club.kind);
    await b.createChallenge(
      club.id,
      uid: 'asha',
      title: 'Group run 5 km',
      kind: ActivityKind.run,
      distanceM: 5000,
      startsAt: DateTime(2026, 12, 7, 6),
      endsAt: DateTime(2026, 12, 7, 9),
      start: (12.97, 77.59),
      finish: (12.99, 77.6),
      plan: const [(12.97, 77.59), (12.98, 77.6), (12.99, 77.6)],
      groupRun: true,
    );
    final run = (await b.challenges(club.id).first).single;
    expect(run.groupRun, isTrue);

    await b.setRsvp(club.id, run.id, uid: 'ravi', myName: 'Ravi', status: RsvpStatus.going);
    await b.setRsvp(club.id, run.id, uid: 'meena', myName: 'Meena', status: RsvpStatus.interested);
    await b.setRsvp(club.id, run.id, uid: 'meena', myName: 'Meena', status: RsvpStatus.notGoing);
    final all = await b.rsvps(club.id, run.id).first;
    expect(all.where((r) => r.status == RsvpStatus.going).map((r) => r.name), ['Ravi']);
    expect(all.where((r) => r.status == RsvpStatus.notGoing).map((r) => r.name), ['Meena']);
    expect(await b.myRsvp(club.id, run.id, 'ravi'), RsvpStatus.going);
    expect(await b.myRsvp(club.id, run.id, 'nobody'), isNull);
  });

  test('admin controls: admins, admins-only chat, removing members', () async {
    final b = ClubsBackend(FakeFirebaseFirestore());
    final club = await b.create(uid: 'asha', myName: 'Asha', name: 'Lake Runners', about: '', kind: ClubKind.running);
    await b.join(club.id, uid: 'ravi', myName: 'Ravi', clubName: club.name, kind: club.kind);
    await b.join(club.id, uid: 'sam', myName: 'Sam', clubName: club.name, kind: club.kind);

    await b.setAdmin(club.id, 'ravi', true);
    await b.setAdminsOnlyChat(club.id, true);
    var c = (await b.watchClub(club.id).first)!;
    expect(c.isAdmin('asha'), isTrue);
    expect(c.isAdmin('ravi'), isTrue);
    expect(c.isAdmin('sam'), isFalse);
    expect(c.canChat('sam'), isFalse);
    expect(c.canChat('ravi'), isTrue);

    await b.removeMember(club.id, 'ravi');
    c = (await b.watchClub(club.id).first)!;
    expect(c.admins, isEmpty);
    expect((await b.members(club.id).first).keys, isNot(contains('ravi')));
  });

  test('only members who are coming get the "start running now" notification', () {
    final now = DateTime(2026, 12, 6, 20);
    final at = DateTime(2026, 12, 7, 6);
    final byClub = {
      'Lake Runners': [_run('a', at), _run('b', at)],
    };
    final items = clubReminderItems(byClub, now, joining: {'a'});
    expect(items.map((i) => i.$1), [DateTime(2026, 12, 7, 5, 30), at]);
    expect(items.last.$2, contains('Start running now'));
    expect(clubReminderItems(byClub, now), isEmpty);
  });

  test('motivation says how far is done and how far to go', () {
    expect(motivation(3200, 5000, 0), "You've covered 3.2 km, only 1.8 km to go. Come on, you can do it!");
    expect(motivation(4600, 5000, 0), contains('400 m'));
    expect(motivation(5000, 5000, 0), contains('Distance done'));
  });

  test('group run defaults to the next 6 AM', () {
    expect(nextMorning(DateTime(2026, 12, 6, 20)), DateTime(2026, 12, 7, 6));
    expect(nextMorning(DateTime(2026, 12, 6, 4)), DateTime(2026, 12, 6, 6));
  });

  test('long routes are thinned for Firestore, keeping both ends', () {
    final r = [for (var i = 0; i < 1000; i++) (12.97 + i * 0.0001, 77.59)];
    final t = thinRoute(r);
    expect(t.length, lessThanOrEqualTo(190));
    expect(t.first, r.first);
    expect(t.last, r.last);
    expect(pathLength(t), closeTo(pathLength(r), 1));
  });

  test('checkpoints: posted with the challenge, card in the chat', () async {
    final b = ClubsBackend(FakeFirebaseFirestore());
    final club = await b.create(uid: 'asha', myName: 'Asha', name: 'Lake Runners', about: '', kind: ClubKind.running);
    final id = await b.createChallenge(
      club.id,
      uid: 'asha',
      title: 'Lake loop',
      kind: ActivityKind.run,
      distanceM: 3000,
      startsAt: DateTime(2026, 12, 8, 6),
      endsAt: DateTime(2026, 12, 11, 6),
      start: (12.97, 77.59),
      finish: (12.99, 77.6),
      checkpoints: const [(12.975, 77.595), (12.985, 77.598)],
    );
    await b.postChallengeCard(club.id, uid: 'asha', myName: 'Asha', id: id, text: 'New challenge: Lake loop');
    final c = (await b.challenges(club.id).first).single;
    expect(c.checkpoints, [(12.975, 77.595), (12.985, 77.598)]);
    final msg = (await b.messages(club.id).first).single;
    expect(msg.challengeId, id);
    expect(
      () => b.createChallenge(
        club.id,
        uid: 'asha',
        title: 'Too many',
        kind: ActivityKind.run,
        distanceM: 3000,
        startsAt: DateTime(2026, 12, 8, 6),
        endsAt: DateTime(2026, 12, 9, 6),
        checkpoints: [for (var i = 0; i < 11; i++) (12.97 + i * 0.001, 77.59)],
      ),
      throwsA(anything),
    );
  });

  test('a checkpoint is passed within 30 m, only with a good signal', () {
    const cp1 = (12.9700, 77.5900), cp2 = (12.9800, 77.5900);
    final t = CheckpointTracker(const [cp1, cp2]);
    expect(t.add((12.9710, 77.5900), 1000), isNull); // ~111 m away
    expect(t.add((12.97025, 77.5900), 2000, accuracy: 40), isNull); // poor signal
    expect(t.add((12.97025, 77.5900), 3000, accuracy: 8), 0); // ~28 m
    expect(t.add((12.97025, 77.5900), 4000), isNull); // already passed
    expect(t.next, 1);
    expect(t.add((12.9800, 77.5901), 9000), 1);
    expect(t.all, isTrue);
    expect(t.passedMs, [3000, 9000]);
  });

  test('checkpoint splits for the report', () {
    expect(checkpointSplitLabels(const [252000, null, 570000]), ['CP1 4:12 (+4:12)', 'CP2 missed', 'CP3 9:30 (+5:18)']);
    final r = RunReport(
      id: 'x',
      title: 'Lake loop',
      clubName: 'Lake Runners',
      kind: ActivityKind.run,
      distanceM: 3000,
      timeMs: 900000,
      splitsMs: const [300000],
      route: const [],
      finishedAt: DateTime(2026, 12, 8, 7),
      checkpointMs: const [252000, null],
    );
    expect(RunReport.fromJson(r.toJson())!.checkpointMs, [252000, null]);
  });

  test('route goes start → checkpoints → destination, leg by leg', () async {
    final legs = <(LatLngPairT, LatLngPairT)>[];
    Future<List<LatLngPairT>> find(LatLngPairT a, LatLngPairT b) async {
      legs.add((a, b));
      return [a, ((a.$1 + b.$1) / 2, (a.$2 + b.$2) / 2), b];
    }

    final r = await routeThrough(find, const [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0)]);
    expect(legs, [((0.0, 0.0), (1.0, 0.0)), ((1.0, 0.0), (1.0, 1.0))]);
    expect(r, [(0.0, 0.0), (0.5, 0.0), (1.0, 0.0), (1.0, 0.5), (1.0, 1.0)]);
  });

  test('deleting an account or a club removes challenge answers and results', () async {
    final db = FakeFirebaseFirestore();
    final b = ClubsBackend(db);
    final club = await b.create(uid: 'asha', myName: 'Asha', name: 'Lake Runners', about: '', kind: ClubKind.running);
    await b.join(club.id, uid: 'ravi', myName: 'Ravi', clubName: club.name, kind: club.kind);
    final id = await b.createChallenge(
      club.id,
      uid: 'asha',
      title: 'Lake loop',
      kind: ActivityKind.run,
      distanceM: 3000,
      startsAt: DateTime(2026, 12, 8, 6),
      endsAt: DateTime(2026, 12, 11, 6),
    );
    await b.setRsvp(club.id, id, uid: 'ravi', myName: 'Ravi', status: RsvpStatus.going);
    await b.setRsvp(club.id, id, uid: 'asha', myName: 'Asha', status: RsvpStatus.going);
    await db.doc('clubs/${club.id}/challenges/$id/results/ravi').set({'name': 'Ravi', 'timeMs': 1, 'distanceM': 3000});
    await b.deleteMe('ravi');
    expect((await db.doc('clubs/${club.id}/challenges/$id/rsvp/ravi').get()).exists, isFalse);
    expect((await db.doc('clubs/${club.id}/challenges/$id/results/ravi').get()).exists, isFalse);
    await b.deleteClub(club.id, 'asha');
    expect((await db.collection('clubs/${club.id}/challenges').get()).docs, isEmpty);
    expect((await db.doc('clubs/${club.id}/challenges/$id/rsvp/asha').get()).exists, isFalse);
  });
}

typedef LatLngPairT = (double, double);
