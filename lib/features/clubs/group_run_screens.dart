import '../../core/i18n/i18n.dart';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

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
import 'widgets/route_map.dart' show LatLngPair;

final _when = DateFormat('EEE d MMM, h:mm a');

/// The next 6:00 AM: the default start of a group run.
DateTime nextMorning(DateTime now, {int hour = 6}) {
  final today = DateTime(now.year, now.month, now.day, hour);
  return today.isAfter(now.add(const Duration(minutes: 30))) ? today : today.add(const Duration(days: 1));
}

/// A club admin plans a group run: taps the start and the finish on the map,
/// the route along roads and paths is drawn, then picks the date and time
/// and posts it to the club.
class NewGroupRunScreen extends ConsumerStatefulWidget {
  const NewGroupRunScreen({super.key, required this.club});

  final Club club;

  @override
  ConsumerState<NewGroupRunScreen> createState() => _NewGroupRunScreenState();
}

class _NewGroupRunScreenState extends ConsumerState<NewGroupRunScreen> {
  final _title = TextEditingController();
  final _place = TextEditingController();
  ActivityKind _kind = ActivityKind.run;
  LatLngPair? _start, _finish, _here;
  List<LatLngPair> _route = const [];
  late DateTime _at = nextMorning(clock.now());
  bool _routing = false, _busy = false;
  String? _error;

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

  Future<void> _tap(LatLngPair p) async {
    if (_start == null || (_start != null && _finish != null)) {
      setState(() {
        _start = p;
        _finish = null;
        _route = const [];
        _error = null;
      });
      return;
    }
    setState(() {
      _finish = p;
      _routing = true;
    });
    final route = await ref.read(routeFinderProvider)(_start!, p);
    if (!mounted || _finish != p) return;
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
      initialDate: _at,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 60)),
      helpText: 'Group run date',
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
      if (!at.isAfter(now)) {
        _error = 'Pick a time that is still to come.';
      } else {
        _at = at;
        _error = null;
      }
    });
  }

  Future<void> _post() async {
    if (_start == null || _finish == null || _route.length < 2) {
      return setState(() => _error = 'Tap the start, then the finish, on the map.');
    }
    if (_meters < 500) return setState(() => _error = 'Make the route at least 0.5 km long.');
    if (!_at.isAfter(clock.now())) return setState(() => _error = 'Pick a start time that is still to come.');
    final me = ref.read(myPublicProfileProvider);
    final b = ref.read(clubsBackendProvider);
    if (me == null || b == null) return;
    setState(() => _busy = true);
    try {
      await b.createChallenge(
        widget.club.id,
        uid: me.uid,
        title: _title.text.trim().isEmpty ? 'Group ${_kind.label.toLowerCase()} ${formatKm(_meters)}' : _title.text,
        kind: _kind,
        // Rounded to 10 m so GPS that cuts a corner still reaches the distance.
        distanceM: ((_meters * 0.97) / 10).round() * 10,
        startsAt: _at,
        endsAt: _at.add(ClubChallenge.groupRunWindow),
        start: _start,
        finish: _finish,
        plan: thinRoute(_route),
        startName: _place.text,
        groupRun: true,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on FriendsFailure catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = "Couldn't post it. Check your internet.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final hint = _start == null
        ? 'Tap the map where the run starts'
        : _finish == null
        ? 'Now tap where it finishes'
        : _routing
        ? 'Finding a route…'
        : 'Route: ${formatKm(_meters)}. Tap again to start over.';
    return Scaffold(
      appBar: AppBar(title: Text(tr('New group run'))),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                ClubMap(
                  plan: _route,
                  start: _start,
                  finish: _finish,
                  me: _here,
                  center: _here ?? widget.club.location,
                  onTap: _tap,
                ),
                Positioned(
                  left: 12,
                  right: 12,
                  top: 12,
                  child: GlassCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: [
                        Icon(
                          _start == null ? Icons.flag_rounded : Icons.sports_score_rounded,
                          color: AppColors.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: Text(hint, style: text.titleSmall)),
                        if (_routing)
                          const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.viewInsetsOf(context).bottom),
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
                          decoration: InputDecoration(labelText: tr('Name (optional)'), counterText: ''),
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
                    label: Text('Starts ${_when.format(_at)}'),
                  ),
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
        ],
      ),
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
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text("Couldn't save. Check your internet.")));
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
