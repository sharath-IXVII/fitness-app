import '../../core/i18n/i18n.dart';
import '../../core/errors.dart';

import 'package:clock/clock.dart';
import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/router.dart' show Routes;

import '../../core/theme/app_colors.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/gradient_button.dart';
import '../friends/friends_backend.dart' show FriendsFailure;
import '../friends/friends_providers.dart';
import 'clubs_providers.dart';
import 'domain/club.dart';
import 'domain/club_challenge.dart';
import 'gps.dart';
import 'widgets/club_map.dart';
import 'widgets/place_search.dart';
import 'widgets/route_map.dart' show LatLngPair;

final _when = DateFormat('EEE d MMM, h:mm a');

/// The next 6:00 AM: the default start of a group run.
DateTime nextMorning(DateTime now, {int hour = 6}) {
  final today = DateTime(now.year, now.month, now.day, hour);
  return today.isAfter(now.add(const Duration(minutes: 30))) ? today : today.add(const Duration(days: 1));
}

enum _Pick { start, checkpoint, finish }

/// A club admin plans a challenge or a group run on the map: taps the
/// source, any checkpoints and the destination; the route along roads
/// through them is drawn. Then the date and time, and it's posted to the
/// club with a card in the chat.
class NewGroupRunScreen extends ConsumerStatefulWidget {
  const NewGroupRunScreen({super.key, required this.club, this.groupRun = true});

  final Club club;

  /// A group run has one start time for everyone; a challenge stays open
  /// for a few days.
  final bool groupRun;

  @override
  ConsumerState<NewGroupRunScreen> createState() => _NewGroupRunScreenState();
}

class _NewGroupRunScreenState extends ConsumerState<NewGroupRunScreen> {
  final _title = TextEditingController();
  final _place = TextEditingController();
  ActivityKind _kind = ActivityKind.run;
  LatLngPair? _start, _finish, _here;
  final List<LatLngPair> _checkpoints = [];
  _Pick _pick = _Pick.start;
  List<LatLngPair> _route = const [];
  late DateTime _at = widget.groupRun ? nextMorning(clock.now()) : clock.now();
  int _days = 3;
  bool _routing = false, _busy = false;
  String? _error;
  int _routeRun = 0;

  /// A searched place to fly to, and the map's centre (to search nearby).
  LatLngPair? _focus, _view;
  final _search = GlobalKey<PlaceSearchBoxState>();
  bool _searching = false;

  bool get _group => widget.groupRun;

  @override
  void initState() {
    super.initState();
    _locate();
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    super.dispose();
  }

  /// Centres the map on the admin (or the club's area) to start with.
  Future<void> _locate() async {
    final gps = ref.read(gpsProvider);
    if (await gps.ensure() != null) return;
    final fix = await gps.current();
    if (fix != null && mounted) setState(() => _here = fix.point);
  }

  void _tap(LatLngPair p) {
    setState(() {
      _error = null;
      switch (_pick) {
        case _Pick.start:
          _start = p;
          if (_finish == null) _pick = _Pick.finish;
        case _Pick.finish:
          _finish = p;
        case _Pick.checkpoint:
          if (_checkpoints.length >= ClubChallenge.maxCheckpoints) {
            _error = 'At most ${ClubChallenge.maxCheckpoints} checkpoints.';
          } else {
            _checkpoints.add(p);
          }
      }
    });
    _reroute();
  }

  /// Draws the route along roads: start → checkpoints → destination.
  Future<void> _reroute() async {
    if (_start == null || _finish == null) {
      setState(() => _route = const []);
      return;
    }
    final run = ++_routeRun;
    setState(() => _routing = true);
    final route = await routeThrough(ref.read(routeFinderProvider), [_start!, ..._checkpoints, _finish!]);
    if (!mounted || run != _routeRun) return;
    setState(() {
      _route = route;
      _routing = false;
    });
  }

  int get _meters => pathLength(_route).round();

  Future<void> _pickTime() async {
    final now = clock.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _at.isBefore(now) ? now : _at,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 60)),
      helpText: _group ? 'Group run date' : 'Challenge start date',
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_at),
      helpText: 'Start time',
    );
    if (time == null || !mounted) return;
    final at = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    setState(() {
      if (_group && !at.isAfter(now)) {
        _error = 'Pick a time that is still to come.';
      } else {
        _at = at;
        _error = null;
      }
    });
  }

  Future<void> _post() async {
    if (_start == null || _finish == null || _route.length < 2) {
      return setState(() => _error = 'Tap the source, then the destination, on the map.');
    }
    if (_meters < 500) return setState(() => _error = 'Make the route at least 0.5 km long.');
    final now = clock.now();
    if (_group && !_at.isAfter(now)) return setState(() => _error = 'Pick a start time that is still to come.');
    final startsAt = _at.isBefore(now) ? now : _at;
    final me = ref.read(myPublicProfileProvider);
    final b = ref.read(clubsBackendProvider);
    if (me == null || b == null) return;
    setState(() => _busy = true);
    try {
      final title = _title.text.trim().isEmpty
          ? '${_group ? 'Group ' : ''}${_kind.label.toLowerCase()} ${formatKm(_meters)}'
          : _title.text.trim();
      final name = title[0].toUpperCase() + title.substring(1);
      final id = await b.createChallenge(
        widget.club.id,
        uid: me.uid,
        title: name,
        kind: _kind,
        // Rounded to 10 m so GPS that cuts a corner still reaches the distance.
        distanceM: ((_meters * 0.97) / 10).round() * 10,
        startsAt: startsAt,
        endsAt: _group ? startsAt.add(ClubChallenge.groupRunWindow) : startsAt.add(Duration(days: _days)),
        start: _start,
        finish: _finish,
        plan: thinRoute(_route),
        startName: _place.text,
        groupRun: _group,
        checkpoints: List.of(_checkpoints),
      );
      // The card in the club chat, with Accept / Nah buttons.
      try {
        await b.postChallengeCard(
          widget.club.id,
          uid: me.uid,
          myName: me.name,
          id: id,
          text: challengeCardText(
            title: name,
            distanceM: _meters,
            checkpoints: _checkpoints.length,
            startsAt: startsAt,
            groupRun: _group,
          ),
        );
      } catch (_) {}
      if (mounted) Navigator.of(context).pop(true);
    } on FriendsFailure catch (e) {
      setState(() => _error = e.message);
    } on FirebaseException catch (e) {
      setState(() => _error = postErrorMessage(e.code));
    } catch (e) {
      setState(() => _error = errorText(e, "Couldn't post it. Check your internet."));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final hint = switch (_pick) {
      _Pick.start => 'Tap the map where it starts (source)',
      _Pick.finish => _finish == null ? 'Now tap the destination' : 'Tap to move the destination',
      _Pick.checkpoint => 'Tap to add checkpoint ${_checkpoints.length + 1} (in order)',
    };
    final status = _routing
        ? 'Finding a route along roads…'
        : _route.length > 1
        ? 'Route ${formatKm(_meters)}'
              '${_checkpoints.isEmpty ? '' : ' · ${_checkpoints.length} checkpoint${_checkpoints.length == 1 ? '' : 's'}'}'
        : null;
    return PopScope(
      // Back closes the keyboard and the search results first.
      canPop: !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _search.currentState?.dismiss();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(tr(_group ? 'New group run' : 'New challenge'))),
        body: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  ClubMap(
                    plan: _route,
                    start: _start,
                    finish: _finish,
                    checkpoints: _checkpoints,
                    me: _here,
                    center: _here ?? widget.club.location,
                    onTap: _tap,
                    focus: _focus,
                    onMoved: (c) => _view = c,
                  ),
                  Positioned(
                    left: 12,
                    right: 12,
                    top: 12,
                    child: GlassCard(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PlaceSearchBox(
                            key: _search,
                            onActive: (a) => setState(() => _searching = a),
                            near: _view ?? _here ?? widget.club.location,
                            hint: switch (_pick) {
                              _Pick.start => 'Search the source, e.g. Mysore Palace',
                              _Pick.checkpoint => 'Search a checkpoint',
                              _Pick.finish => 'Search the destination',
                            },
                            onPick: (place) {
                              if (_pick == _Pick.start && _place.text.trim().isEmpty) {
                                _place.text = place.name.length > 40 ? place.name.substring(0, 40) : place.name;
                              }
                              setState(() => _focus = place.point);
                              _tap(place.point);
                            },
                          ),
                          const SizedBox(height: 8),
                          SegmentedButton<_Pick>(
                            showSelectedIcon: false,
                            style: const ButtonStyle(
                              visualDensity: VisualDensity.compact,
                              padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 4)),
                              textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                            ),
                            segments: const [
                              ButtonSegment(value: _Pick.start, label: Text('Source', maxLines: 1, softWrap: false)),
                              ButtonSegment(
                                value: _Pick.checkpoint,
                                label: Text('Checkpoint', maxLines: 1, softWrap: false),
                              ),
                              ButtonSegment(
                                value: _Pick.finish,
                                label: Text('Destination', maxLines: 1, softWrap: false),
                              ),
                            ],
                            selected: {_pick},
                            onSelectionChanged: (v) => setState(() => _pick = v.first),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(child: Text(hint, style: text.titleSmall)),
                              if (_routing)
                                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                              if (_checkpoints.isNotEmpty)
                                IconButton(
                                  tooltip: tr('Remove last checkpoint'),
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.undo_rounded),
                                  onPressed: () {
                                    setState(() => _checkpoints.removeLast());
                                    _reroute();
                                  },
                                ),
                            ],
                          ),
                          if (status != null) Text(status, style: text.bodySmall),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // While searching, the form steps aside so the map and the
            // results stay above the keyboard.
            if (!_searching)
              Flexible(
                child: SingleChildScrollView(
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 8,
                            children: [
                              for (final k in ActivityKind.values)
                                ChoiceChip(
                                  avatar: Icon(k.icon, size: 18),
                                  label: Text(k.label),
                                  selected: _kind == k,
                                  onSelected: (_) => setState(() => _kind = k),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _title,
                                  maxLength: 60,
                                  decoration: InputDecoration(
                                    labelText: tr('Name'),
                                    hintText: tr('Optional'),
                                    counterText: '',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _place,
                                  maxLength: 40,
                                  decoration: InputDecoration(
                                    labelText: tr('Meeting point'),
                                    hintText: tr('Lake gate'),
                                    counterText: '',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _pickTime,
                            icon: const Icon(Icons.event_rounded),
                            label: Text(
                              !_group && !_at.isAfter(clock.now())
                                  ? 'Starts now (tap to change)'
                                  : 'Starts ${_when.format(_at)}',
                            ),
                          ),
                          if (!_group) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(tr('Open for'), style: text.bodyMedium),
                                for (final d in const [1, 3, 7])
                                  ChoiceChip(
                                    label: Text('$d day${d == 1 ? '' : 's'}'),
                                    selected: _days == d,
                                    onSelected: (_) => setState(() => _days = d),
                                  ),
                              ],
                            ),
                          ],
                          if (_error != null) ...[
                            const SizedBox(height: 6),
                            Text(_error!, style: text.bodySmall?.copyWith(color: AppColors.danger)),
                          ],
                          const SizedBox(height: 8),
                          GradientButton(
                            label: _busy ? 'Posting…' : 'Post to ${widget.club.name}',
                            icon: Icons.send_rounded,
                            onPressed: _busy || _routing ? null : _post,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What to tell the user when the server refuses a write, by error code.
String postErrorMessage(String code) => switch (code) {
  'permission-denied' =>
    "The club server didn't allow this. Only club admins can post challenges; "
        'if you are one, the app may need an update on the server side. Try again later.',
  'unavailable' || 'deadline-exceeded' => "Couldn't reach the server. Check your internet.",
  'unauthenticated' => 'Please sign in again, then try.',
  _ => "Couldn't post it ($code). Try again.",
};

/// The chat text of a new challenge's card.
String challengeCardText({
  required String title,
  required int distanceM,
  required int checkpoints,
  required DateTime startsAt,
  required bool groupRun,
}) {
  final cps = checkpoints == 0 ? '' : ' · $checkpoints checkpoint${checkpoints == 1 ? '' : 's'}';
  return '${groupRun ? '🏃 New group run' : '🔥 New challenge'}: $title · ${formatKm(distanceM)}$cps. '
      'Starts ${_when.format(startsAt)}. Are you in?';
}

/// The challenge card in the club chat: what it is, "Accept the challenge 💪"
/// or "Nah, I'll stay lazy 😴", how many accepted and who.
class ChallengeChatCard extends ConsumerWidget {
  const ChallengeChatCard({super.key, required this.clubId, required this.challengeId, required this.fallback});

  final String clubId;
  final String challengeId;

  /// The message text, shown if the challenge was deleted.
  final String fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final c = (ref.watch(clubChallengesProvider(clubId)).value ?? const <ClubChallenge>[])
        .where((c) => c.id == challengeId)
        .firstOrNull;
    if (c == null) {
      return GlassCard(
        padding: const EdgeInsets.all(14),
        child: Text('$fallback\n(This challenge was removed.)', style: text.bodyMedium),
      );
    }
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(c.kind.icon, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  c.groupRun ? 'GROUP RUN' : 'CLUB CHALLENGE',
                  style: text.labelSmall?.copyWith(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(c.title, style: text.titleMedium),
          Text(
            [
              '${c.kind.label} ${c.distanceLabel}',
              if (c.checkpoints.isNotEmpty) '${c.checkpoints.length} checkpoint${c.checkpoints.length == 1 ? '' : 's'}',
              'starts ${_when.format(c.startsAt)}',
            ].join(' · '),
            style: text.bodySmall,
          ),
          const SizedBox(height: 10),
          AcceptChallengeButtons(challenge: c),
        ],
      ),
    );
  }
}

/// "Accept the challenge 💪" / "Nah, I'll stay lazy 😴", the counts, who
/// accepted, and the route once you're in.
class AcceptChallengeButtons extends ConsumerStatefulWidget {
  const AcceptChallengeButtons({super.key, required this.challenge, this.showRoute = true});

  final ClubChallenge challenge;
  final bool showRoute;

  @override
  ConsumerState<AcceptChallengeButtons> createState() => _AcceptChallengeButtonsState();
}

class _AcceptChallengeButtonsState extends ConsumerState<AcceptChallengeButtons> {
  bool _busy = false;

  Future<void> _answer(RsvpStatus s) async {
    final me = ref.read(myPublicProfileProvider);
    final b = ref.read(clubsBackendProvider);
    if (me == null || b == null) return;
    setState(() => _busy = true);
    try {
      await b.setRsvp(widget.challenge.clubId, widget.challenge.id, uid: me.uid, myName: me.name, status: s);
      await ref.read(replanClubRemindersProvider)();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s == RsvpStatus.going
                  ? "You're in! 💪 Open the challenge to see the route."
                  : 'No worries. You can still change your mind.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e is FirebaseException ? postErrorMessage(e.code) : "Couldn't save. Check your internet."),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.challenge;
    final text = Theme.of(context).textTheme;
    final me = ref.watch(myPublicProfileProvider)?.uid;
    final all = ref.watch(groupRunRsvpsProvider((c.clubId, c.id))).value ?? const <Rsvp>[];
    final mine = all.where((r) => r.uid == me).firstOrNull?.status;
    final accepted = [
      for (final r in all)
        if (r.status == RsvpStatus.going) r,
    ];
    final lazy = all.where((r) => r.status == RsvpStatus.notGoing).length;
    final over = !clock.now().isBefore(c.endsAt);
    final going = mine == RsvpStatus.going;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!over) ...[
          FilledButton.icon(
            onPressed: _busy || going ? null : () => _answer(RsvpStatus.going),
            icon: Icon(going ? Icons.check_circle_rounded : Icons.local_fire_department_rounded),
            label: Text(going ? "You're in! 💪" : acceptLabel),
          ),
          const SizedBox(height: 6),
          OutlinedButton(
            onPressed: _busy || mine == RsvpStatus.notGoing ? null : () => _answer(RsvpStatus.notGoing),
            child: Text(mine == RsvpStatus.notGoing ? 'Staying lazy today 😴' : lazyLabel),
          ),
          const SizedBox(height: 8),
        ],
        Text(
          '${accepted.length} accepted 💪 · $lazy staying lazy 😴',
          style: text.titleSmall?.copyWith(color: AppColors.primary),
        ),
        if (accepted.isNotEmpty)
          Text(
            accepted.take(8).map((r) => r.uid == me ? 'You' : r.name).join(', ') +
                (accepted.length > 8 ? ' and ${accepted.length - 8} more' : ''),
            style: text.bodySmall,
          ),
        if (going && widget.showRoute) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => context.push(Routes.clubChallenge, extra: c),
            icon: const Icon(Icons.map_rounded),
            label: Text(tr('See the route and start')),
          ),
        ],
      ],
    );
  }
}

/// On a group run: Participating / Interested / Not going, the counts, and
/// (for admins) who is coming.
class GroupRunRsvpCard extends ConsumerStatefulWidget {
  const GroupRunRsvpCard({super.key, required this.challenge, required this.admin});

  final ClubChallenge challenge;
  final bool admin;

  @override
  ConsumerState<GroupRunRsvpCard> createState() => _GroupRunRsvpCardState();
}

class _GroupRunRsvpCardState extends ConsumerState<GroupRunRsvpCard> {
  bool _busy = false;

  Future<void> _answer(RsvpStatus s) async {
    final me = ref.read(myPublicProfileProvider);
    final b = ref.read(clubsBackendProvider);
    if (me == null || b == null) return;
    setState(() => _busy = true);
    try {
      await b.setRsvp(widget.challenge.clubId, widget.challenge.id, uid: me.uid, myName: me.name, status: s);
      await ref.read(replanClubRemindersProvider)();
      if (mounted && s.notify) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("You'll get a notification at ${_when.format(widget.challenge.startsAt)} to start running."),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e is FirebaseException ? postErrorMessage(e.code) : "Couldn't save. Check your internet."),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.challenge;
    final text = Theme.of(context).textTheme;
    final me = ref.watch(myPublicProfileProvider)?.uid;
    final all = ref.watch(groupRunRsvpsProvider((c.clubId, c.id))).value ?? const <Rsvp>[];
    final mine = all.where((r) => r.uid == me).firstOrNull?.status;
    List<Rsvp> by(RsvpStatus s) => [
      for (final r in all)
        if (r.status == s) r,
    ];
    final going = by(RsvpStatus.going), interested = by(RsvpStatus.interested), no = by(RsvpStatus.notGoing);
    final over = !clock.now().isBefore(c.endsAt);
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.groups_rounded, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(child: Text(tr('Are you coming?'), style: text.titleMedium)),
              Text('${going.length} running', style: text.titleSmall?.copyWith(color: AppColors.primary)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${going.length} participating · ${interested.length} interested · ${no.length} not going',
            style: text.bodySmall,
          ),
          const SizedBox(height: 10),
          if (!over)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in RsvpStatus.values)
                  ChoiceChip(
                    avatar: Icon(s.icon, size: 18),
                    label: Text(s.label),
                    selected: mine == s,
                    onSelected: _busy ? null : (_) => _answer(s),
                  ),
              ],
            ),
          if (mine?.notify ?? false)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                "We'll notify you at ${DateFormat('h:mm a').format(c.startsAt)} to start running.",
                style: text.bodySmall,
              ),
            ),
          if (widget.admin && (going.isNotEmpty || interested.isNotEmpty)) ...[
            const Divider(height: 24),
            Text(tr('Who is joining'), style: text.titleSmall),
            const SizedBox(height: 6),
            for (final r in [...going, ...interested])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Icon(r.status.icon, size: 18, color: AppColors.primary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(r.name, style: text.bodyMedium)),
                    Text(r.status.label, style: text.bodySmall),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Posts a finished run's time and distance to the member's chosen clubs'
/// chats. Only time, distance and pace: never the route.
Future<void> postRunToClubs(BuildContext context, WidgetRef ref, String summary) async {
  final b = ref.read(clubsBackendProvider);
  final me = ref.read(myPublicProfileProvider);
  if (b == null || me == null) return;
  final ids = ref.read(myClubIdsProvider).value ?? const <String>{};
  final clubs = <Club>[];
  for (final id in ids) {
    try {
      final c = await b.watchClub(id).first;
      if (c != null && c.canChat(me.uid)) clubs.add(c);
    } catch (_) {}
  }
  if (!context.mounted) return;
  if (clubs.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Join a club to share your runs there.')));
    return;
  }
  final picked = await showDialog<Set<String>>(
    context: context,
    builder: (d) {
      final chosen = <String>{for (final c in clubs) c.id};
      return StatefulBuilder(
        builder: (d, set) => AlertDialog(
          title: Text(tr('Share to my clubs')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(summary, style: Theme.of(d).textTheme.bodyMedium),
                const SizedBox(height: 8),
                for (final c in clubs)
                  CheckboxListTile(
                    value: chosen.contains(c.id),
                    title: Text(c.name),
                    onChanged: (v) => set(() => v == true ? chosen.add(c.id) : chosen.remove(c.id)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(d).pop(), child: Text(tr('Cancel'))),
            TextButton(onPressed: () => Navigator.of(d).pop(chosen), child: Text(tr('Post'))),
          ],
        ),
      );
    },
  );
  if (picked == null || picked.isEmpty) return;
  var sent = 0;
  for (final id in picked) {
    try {
      await b.send(id, uid: me.uid, myName: me.name, text: summary);
      sent++;
    } catch (_) {}
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent == picked.length ? 'Posted to $sent club${sent == 1 ? '' : 's'}.' : "Couldn't post to every club.",
        ),
      ),
    );
  }
}
