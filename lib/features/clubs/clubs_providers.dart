import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:share_plus/share_plus.dart';

import '../../core/reminders.dart';
import '../../core/storage.dart';
import '../friends/friends_providers.dart';
import 'clubs_backend.dart';
import 'domain/club.dart';
import 'domain/club_challenge.dart';
import 'domain/run_report.dart';

/// Clubs need an online account, like Friends; null in demo mode.
final clubsBackendProvider = Provider<ClubsBackend?>((ref) {
  final friends = ref.watch(friendsBackendProvider);
  return friends == null ? null : ClubsBackend(friends.db);
});

/// Errors out when the first answer takes too long (no internet, or the
/// database isn't set up), instead of loading for ever.
Stream<T> firstWithin<T>(Stream<T> s, {Duration limit = const Duration(seconds: 15)}) {
  var got = false;
  return s
      .map((v) {
        got = true;
        return v;
      })
      .timeout(
        limit,
        onTimeout: (sink) {
          if (!got) sink.addError(TimeoutException('No answer from the server'));
        },
      );
}

final discoverClubsProvider = StreamProvider.autoDispose<List<Club>>((ref) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(const []);
  return firstWithin(b.discover());
});

/// Where this user is, for "clubs near me". Null until they allow it.
class MyAreaNotifier extends Notifier<(double, double)?> {
  @override
  (double, double)? build() => null;

  // ignore: use_setters_to_change_properties
  void set((double, double) p) => state = p;
}

final myAreaProvider = NotifierProvider<MyAreaNotifier, (double, double)?>(MyAreaNotifier.new);

final nearbyClubsProvider = StreamProvider.autoDispose<List<Club>>((ref) {
  final b = ref.watch(clubsBackendProvider), at = ref.watch(myAreaProvider);
  if (b == null || at == null) return Stream.value(const []);
  return firstWithin(b.nearby(at.$1, at.$2));
});

final myClubIdsProvider = StreamProvider<Set<String>>((ref) {
  final b = ref.watch(clubsBackendProvider), uid = ref.watch(friendsUidProvider);
  if (b == null || uid == null) return Stream.value(const {});
  return b.myClubIds(uid);
});

final clubProvider = StreamProvider.autoDispose.family<Club?, String>((ref, id) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(null);
  return b.watchClub(id);
});

final clubMessagesProvider = StreamProvider.autoDispose.family<List<ClubMessage>, String>((ref, id) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(const []);
  return b.messages(id);
});

final clubMembersProvider = StreamProvider.autoDispose.family<Map<String, String>, String>((ref, id) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(const {});
  return b.members(id);
});

/// People whose club messages this user chose to hide (after blocking them).
/// Kept on this phone.
class HiddenPeopleNotifier extends Notifier<Set<String>> {
  static const key = 'clubs.hidden.v1';

  @override
  Set<String> build() {
    final raw = ref.read(sharedPrefsProvider).getString(key);
    if (raw == null) return const {};
    try {
      return {for (final v in jsonDecode(raw) as List<dynamic>) v as String};
    } catch (_) {
      return const {};
    }
  }

  Future<void> hide(String uid) async {
    state = {...state, uid};
    await ref.read(sharedPrefsProvider).setString(key, jsonEncode(state.toList()));
  }
}

final hiddenPeopleProvider = NotifierProvider<HiddenPeopleNotifier, Set<String>>(HiddenPeopleNotifier.new);

final clubChallengesProvider = StreamProvider.autoDispose.family<List<ClubChallenge>, String>((ref, club) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(const []);
  return b.challenges(club);
});

final challengeResultsProvider = StreamProvider.autoDispose.family<List<ChallengeResult>, (String, String)>((ref, k) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(const []);
  return b.results(k.$1, k.$2);
});

/// Answers to a group run: (club, challenge).
final groupRunRsvpsProvider = StreamProvider.autoDispose.family<List<Rsvp>, (String, String)>((ref, k) {
  final b = ref.watch(clubsBackendProvider);
  if (b == null) return Stream.value(const []);
  return b.rsvps(k.$1, k.$2);
});

/// Bonus XP by id (once each): club challenges (by challenge id) and
/// invites (`ref-joined`, `ref-UID`). Kept on this phone and added to
/// the level.
class ClubXpNotifier extends Notifier<Map<String, int>> {
  static const key = 'clubs.xp.v1';

  @override
  Map<String, int> build() {
    final raw = ref.read(sharedPrefsProvider).getString(key);
    if (raw == null) return const {};
    try {
      return {for (final e in (jsonDecode(raw) as Map<String, dynamic>).entries) e.key: (e.value as num).toInt()};
    } catch (_) {
      return const {};
    }
  }

  /// Awards [xp] for [challengeId] unless it was already awarded; returns
  /// the XP newly given.
  Future<int> award(String challengeId, int xp) async {
    if (state.containsKey(challengeId)) return 0;
    state = {...state, challengeId: xp};
    await ref.read(sharedPrefsProvider).setString(key, jsonEncode(state));
    return xp;
  }
}

final clubXpProvider = NotifierProvider<ClubXpNotifier, Map<String, int>>(ClubXpNotifier.new);

/// The user's own challenge reports, on this phone only. Each one is
/// removed [RunReport.keepFor] after finishing.
class RunReportsNotifier extends Notifier<List<RunReport>> {
  static const key = 'clubs.reports.v1';

  @override
  List<RunReport> build() {
    final raw = ref.read(sharedPrefsProvider).getString(key);
    if (raw == null) return const [];
    try {
      final now = clock.now();
      final all = [for (final j in jsonDecode(raw) as List<dynamic>) ?RunReport.fromJson(j as Map<String, dynamic>)];
      final live = [
        for (final r in all)
          if (!r.expired(now)) r,
      ];
      if (live.length != all.length) _write(live);
      return live;
    } catch (_) {
      return const [];
    }
  }

  void _write(List<RunReport> list) =>
      ref.read(sharedPrefsProvider).setString(key, jsonEncode([for (final r in list) r.toJson()]));

  Future<void> add(RunReport r) async {
    state = [r, ...state.where((o) => o.id != r.id)];
    _write(state);
  }

  /// Drops reports whose time is up (called when a report screen opens).
  void prune() {
    final now = clock.now();
    if (state.any((r) => r.expired(now))) {
      state = [
        for (final r in state)
          if (!r.expired(now)) r,
      ];
      _write(state);
    }
  }
}

final runReportsProvider = NotifierProvider<RunReportsNotifier, List<RunReport>>(RunReportsNotifier.new);

/// The report for one challenge, if it's still kept.
final runReportProvider = Provider.family<RunReport?, String>((ref, id) {
  final now = clock.now();
  return ref.watch(runReportsProvider).where((r) => r.id == id && !r.expired(now)).firstOrNull;
});

/// Shares plain text through the phone's share sheet. Overridden in tests.
final shareTextProvider = Provider<Future<void> Function(String text)>(
  (ref) =>
      (text) async => SharePlus.instance.share(ShareParams(text: text)),
);

/// Reminders for the challenges in [byClub] (club name → its challenges)
/// that start within the next week: 15 minutes before, and at the start.
/// Group runs only remind members who said they're participating or
/// interested ([joining] holds those group run ids), and at the start time
/// say "start running now".
List<(DateTime, String, String)> clubReminderItems(
  Map<String, List<ClubChallenge>> byClub,
  DateTime now, {
  Set<String> joining = const {},
}) => [
  for (final MapEntry(key: club, value: list) in byClub.entries)
    for (final c in list)
      if (c.groupRun &&
          joining.contains(c.id) &&
          c.startsAt.isAfter(now) &&
          c.startsAt.isBefore(now.add(const Duration(days: 7)))) ...[
        (
          c.startsAt.subtract(const Duration(minutes: 30)),
          '${c.title} in 30 minutes 🏃',
          '$club group run${c.startName.isEmpty ? '' : ' from ${c.startName}'}. Turn on location and head to the start.',
        ),
        (
          c.startsAt,
          'Start running now! 🏁 ${c.title}',
          '$club: the group run has started. Open FittArc and tap Start; your timer starts when you do.',
        ),
      ] else if (!c.groupRun && c.startsAt.isAfter(now) && c.startsAt.isBefore(now.add(const Duration(days: 7)))) ...[
        (
          c.startsAt.subtract(const Duration(minutes: 15)),
          '${c.title} starts in 15 minutes',
          '$club: get ready${c.startName.isEmpty ? '' : ' at ${c.startName}'}. Turn on location and head to the start.',
        ),
        (c.startsAt, '${c.title} has started! 🏁', '$club: open FittArc and tap Start challenge.'),
      ],
];

/// Plans the reminders for every club challenge this user can join.
Future<void> planClubReminders(Ref ref) async {
  final b = ref.read(clubsBackendProvider);
  final ids = ref.read(myClubIdsProvider).value ?? const <String>{};
  if (b == null) return;
  final uid = ref.read(friendsUidProvider);
  final byClub = <String, List<ClubChallenge>>{};
  final joining = <String>{};
  final now = clock.now();
  for (final id in ids) {
    try {
      final club = await b.watchClub(id).first;
      if (club == null) continue;
      final list = await b.challenges(id).first;
      byClub[club.name] = list;
      for (final c in list) {
        if (!c.groupRun || uid == null || !c.startsAt.isAfter(now)) continue;
        if ((await b.myRsvp(id, c.id, uid))?.notify ?? false) joining.add(c.id);
      }
    } catch (_) {}
  }
  await Reminders.scheduleClub(clubReminderItems(byClub, clock.now(), joining: joining));
}

final clubReminderPlannerProvider = Provider<void>((ref) {
  ref.listen(myClubIdsProvider, (_, _) => planClubReminders(ref), fireImmediately: true);
});

/// When this user last read each club's chat (ms since epoch), on this phone.
class ClubSeenNotifier extends Notifier<Map<String, int>> {
  static const key = 'clubs.seen.v1';

  @override
  Map<String, int> build() {
    final raw = ref.read(sharedPrefsProvider).getString(key);
    if (raw == null) return const {};
    try {
      return {for (final e in (jsonDecode(raw) as Map<String, dynamic>).entries) e.key: (e.value as num).toInt()};
    } catch (_) {
      return const {};
    }
  }

  void seen(String club, DateTime at) {
    if ((state[club] ?? 0) >= at.millisecondsSinceEpoch) return;
    state = {...state, club: at.millisecondsSinceEpoch};
    ref.read(sharedPrefsProvider).setString(key, jsonEncode(state));
  }
}

final clubSeenProvider = NotifierProvider<ClubSeenNotifier, Map<String, int>>(ClubSeenNotifier.new);

/// Messages from others in [club] since this user last read the chat.
final clubUnreadProvider = Provider.autoDispose.family<int, String>((ref, club) {
  final me = ref.watch(friendsUidProvider);
  final seen = ref.watch(clubSeenProvider)[club] ?? 0;
  final msgs = ref.watch(clubMessagesProvider(club)).value ?? const <ClubMessage>[];
  return msgs.where((m) => m.uid != me && m.at.millisecondsSinceEpoch > seen).length;
});

/// Plans club reminders again now (after answering a group run).
final replanClubRemindersProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => planClubReminders(ref),
);
