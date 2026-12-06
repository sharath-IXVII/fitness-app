import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:fitalarm/features/clubs/clubs_backend.dart';
import 'package:fitalarm/features/clubs/clubs_providers.dart' show clubReminderItems;
import 'package:fitalarm/features/clubs/domain/club.dart';
import 'package:fitalarm/features/clubs/domain/club_challenge.dart';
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
}
