import '../../core/i18n/i18n.dart';
import '../../core/errors.dart';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/gradient_button.dart';
import '../../core/widgets/page_background.dart';
import '../friends/friends_backend.dart' show FriendsFailure;
import '../friends/friends_providers.dart';
import 'challenge_screens.dart';
import 'clubs_providers.dart';
import 'group_run_screens.dart' show ChallengeChatCard;
import 'domain/club.dart';
import 'join_club_screen.dart';

/// One club: its chat for members, or a Join button for everyone else.
class ClubScreen extends ConsumerStatefulWidget {
  const ClubScreen({super.key, required this.id});

  final String id;

  @override
  ConsumerState<ClubScreen> createState() => _ClubScreenState();
}

class _ClubScreenState extends ConsumerState<ClubScreen> {
  final _input = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _say(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _run(Future<void> Function() action, String failed) async {
    setState(() => _busy = true);
    try {
      await action();
    } on FriendsFailure catch (e) {
      _say(e.message);
    } catch (e) {
      _say(errorText(e, failed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    final problem = messageProblem(_input.text);
    if (problem != null) return setState(() => _error = problem);
    final me = ref.read(myPublicProfileProvider)!;
    final text = _input.text;
    setState(() => _error = null);
    _input.clear();
    await _run(
      () => ref.read(clubsBackendProvider)!.send(widget.id, uid: me.uid, myName: me.name, text: text),
      "Couldn't send. Check your internet.",
    );
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.of(d).pop(false), child: Text(tr('Cancel'))),
            TextButton(onPressed: () => Navigator.of(d).pop(true), child: Text(action)),
          ],
        ),
      ) ==
      true;

  Future<void> _messageActions(Club club, ClubMessage m, String me) async {
    final mine = m.uid == me, owner = club.isAdmin(me);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (s) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (mine || owner)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text(tr('Delete message')),
                onTap: () => Navigator.of(s).pop('delete'),
              ),
            if (!mine) ...[
              ListTile(
                leading: const Icon(Icons.flag_outlined),
                title: Text(tr('Report message')),
                onTap: () => Navigator.of(s).pop('report'),
              ),
              ListTile(
                leading: const Icon(Icons.block_rounded),
                title: Text('Block ${m.name}'),
                subtitle: const Text("You won't see their messages"),
                onTap: () => Navigator.of(s).pop('block'),
              ),
              if (owner && m.uid != club.ownerUid)
                ListTile(
                  leading: const Icon(Icons.person_remove_outlined),
                  title: Text('Remove ${m.name} from the club'),
                  onTap: () => Navigator.of(s).pop('remove'),
                ),
            ],
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final b = ref.read(clubsBackendProvider)!;
    switch (choice) {
      case 'delete':
        await _run(() => b.deleteMessage(club.id, m.id), "Couldn't delete. Check your internet.");
      case 'report':
        await _run(() async {
          await b.report(me: me, club: club.id, message: m, reason: 'Reported from the club chat');
          _say('Thanks. We will review it.');
        }, "Couldn't report. Check your internet.");
      case 'block':
        if (!await _confirm('Block ${m.name}?', "You won't see their messages in any club.", 'Block')) return;
        await ref.read(hiddenPeopleProvider.notifier).hide(m.uid);
        await _run(() => ref.read(friendsBackendProvider)!.block(me, m.uid), "Couldn't block. Check your internet.");
      case 'remove':
        if (!await _confirm('Remove ${m.name}?', "They can't join this club again.", 'Remove')) return;
        await _run(() => b.removeMember(club.id, m.uid), "Couldn't remove. Check your internet.");
    }
  }

  Future<void> _menu(Club club, String me, String action) async {
    final b = ref.read(clubsBackendProvider)!;
    if (action == 'leave') {
      if (!await _confirm('Leave ${club.name}?', 'You can join again later.', 'Leave')) return;
      await _run(() => b.leave(club.id, me), "Couldn't leave. Check your internet.");
    } else if (action == 'members') {
      await _members(club, me);
    } else if (action == 'lock') {
      final on = !club.adminsOnlyChat;
      await _run(() => b.setAdminsOnlyChat(club.id, on), "Couldn't change it. Check your internet.");
      if (mounted) _say(on ? 'Only admins can send messages now.' : 'Everyone can send messages now.');
    } else if (action == 'delete') {
      if (!await _confirm('Delete ${club.name}?', 'The club and its chat are removed for everyone.', 'Delete')) return;
      await _run(() => b.deleteClub(club.id, me), "Couldn't delete. Check your internet.");
      if (mounted) Navigator.of(context).pop();
    }
  }

  /// Members and admins, like a WhatsApp group's info page: the owner makes
  /// or unmakes admins; admins remove members.
  Future<void> _members(Club club, String me) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (s) => Consumer(
      builder: (s, ref, _) {
        final text = Theme.of(s).textTheme;
        final c = ref.watch(clubProvider(club.id)).value ?? club;
        final members = ref.watch(clubMembersProvider(club.id)).value ?? const <String, String>{};
        final sorted = members.entries.toList()
          ..sort((a, b) {
            int rank(String uid) => uid == c.ownerUid ? 0 : (c.admins.contains(uid) ? 1 : 2);
            final byRank = rank(a.key).compareTo(rank(b.key));
            return byRank != 0 ? byRank : a.value.toLowerCase().compareTo(b.value.toLowerCase());
          });
        final b = ref.read(clubsBackendProvider)!;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(s).height * 0.75),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                  child: Text('${members.length} members', style: text.titleLarge),
                ),
                if (c.ownerUid == me)
                  SwitchListTile(
                    title: Text(tr('Only admins can send messages')),
                    subtitle: Text(tr('Members can still read the chat and join group runs.')),
                    value: c.adminsOnlyChat,
                    onChanged: (v) =>
                        _run(() => b.setAdminsOnlyChat(c.id, v), "Couldn't change it. Check your internet."),
                  ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final MapEntry(key: uid, value: name) in sorted)
                        ListTile(
                          leading: CircleAvatar(child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase())),
                          title: Text(uid == me ? '$name (you)' : name),
                          subtitle: Text(
                            uid == c.ownerUid
                                ? 'Owner'
                                : c.admins.contains(uid)
                                ? 'Admin'
                                : 'Member',
                          ),
                          trailing: uid == me || uid == c.ownerUid || !c.isAdmin(me)
                              ? null
                              : PopupMenuButton<String>(
                                  onSelected: (a) async {
                                    if (a == 'admin') {
                                      await _run(
                                        () => b.setAdmin(c.id, uid, !c.admins.contains(uid)),
                                        "Couldn't change it. Check your internet.",
                                      );
                                    } else if (a == 'remove') {
                                      if (!await _confirm(
                                        'Remove $name?',
                                        "They can't join this club again.",
                                        'Remove',
                                      )) {
                                        return;
                                      }
                                      await _run(
                                        () => b.removeMember(c.id, uid),
                                        "Couldn't remove. Check your internet.",
                                      );
                                    }
                                  },
                                  itemBuilder: (_) => [
                                    if (c.ownerUid == me)
                                      PopupMenuItem(
                                        value: 'admin',
                                        child: Text(c.admins.contains(uid) ? 'Dismiss as admin' : 'Make admin'),
                                      ),
                                    PopupMenuItem(value: 'remove', child: Text('Remove $name')),
                                  ],
                                ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  /// Shows the club's invite code to copy or share (the admin makes it the
  /// first time).
  Future<void> _invite(Club club) async {
    var code = club.code;
    if (code == null) {
      setState(() => _busy = true);
      try {
        code = await ref.read(clubsBackendProvider)!.inviteCode(club.id);
      } catch (e) {
        _say(errorText(e, "Couldn't make an invite code. Check your internet."));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (code == null || !mounted) return;
    final link = clubInviteLink(code);
    final message =
        'Join my club "${club.name}" on FittArc: $link\n(Or open FittArc → Friends → Clubs → Enter club code: $code)';
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(tr('Invite people')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr('Share this code. Anyone with FittArc can join with it.')),
            const SizedBox(height: 14),
            SelectableText(link, textAlign: TextAlign.center),
            const SizedBox(height: 10),
            SelectableText(
              code!,
              style: Theme.of(d).textTheme.displaySmall?.copyWith(letterSpacing: 6, fontWeight: FontWeight.w800),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: link));
              Navigator.of(d).pop();
              _say('Invite link copied.');
            },
            child: Text(tr('Copy link')),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(d).pop();
              ref.read(shareTextProvider)(message);
            },
            child: Text(tr('Share')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final me = ref.watch(myPublicProfileProvider);
    final club = ref.watch(clubProvider(widget.id));
    final c = club.value;
    if (me == null || c == null) {
      return Scaffold(
        appBar: AppBar(title: Text(tr('Club'))),
        body: PageBackground(
          child: Center(
            child: club.isLoading
                ? const CircularProgressIndicator()
                : Text(tr('This club is no longer here.'), style: text.bodyLarge),
          ),
        ),
      );
    }
    final owner = c.ownerUid == me.uid;
    final admin = c.isAdmin(me.uid);
    // Membership is what the club says, so someone removed by the owner sees Join.
    final member = ref.watch(clubMembersProvider(widget.id)).value?.containsKey(me.uid) ?? false;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (admin)
              Text(
                owner ? tr('You are the admin') : tr('You are an admin'),
                style: Theme.of(context).textTheme.labelSmall,
              ),
          ],
        ),
        actions: [
          if (member && (c.code != null || owner))
            IconButton(
              tooltip: tr('Invite people'),
              icon: const Icon(Icons.person_add_alt_1_rounded),
              onPressed: () => _invite(c),
            ),
          if (member)
            PopupMenuButton<String>(
              tooltip: tr('Club options'),
              onSelected: (a) => _menu(c, me.uid, a),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'members', child: Text(tr('Members & admins'))),
                if (owner)
                  PopupMenuItem(
                    value: 'lock',
                    child: Text(
                      c.adminsOnlyChat ? tr('Let everyone send messages') : tr('Only admins can send messages'),
                    ),
                  ),
                if (!owner) PopupMenuItem(value: 'leave', child: Text(tr('Leave club'))),
                if (owner) PopupMenuItem(value: 'delete', child: Text(tr('Delete club'))),
              ],
            ),
        ],
      ),
      body: PageBackground(
        child: member
            ? DefaultTabController(
                length: 2,
                child: Column(
                  children: [
                    const TabBar(
                      tabs: [
                        Tab(icon: Icon(Icons.chat_bubble_outline_rounded), text: 'Chat'),
                        Tab(icon: Icon(Icons.flag_outlined), text: 'Challenges'),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          _chat(c, me.uid),
                          ClubChallengesTab(club: c, admin: admin),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            : _about(c, me.uid, me.name),
      ),
    );
  }

  Widget _about(Club c, String uid, String name) {
    final text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Icon(c.kind.icon, size: 56, color: AppColors.primary),
        const SizedBox(height: 12),
        Text(c.name, style: text.headlineSmall, textAlign: TextAlign.center),
        Text('${c.kind.label} · started by ${c.ownerName}', style: text.bodyMedium, textAlign: TextAlign.center),
        if (c.about.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(c.about, style: text.bodyLarge, textAlign: TextAlign.center),
        ],
        const SizedBox(height: 24),
        GradientButton(
          label: _busy ? 'Joining…' : 'Join club',
          icon: Icons.group_add_rounded,
          onPressed: _busy
              ? null
              : () => _run(
                  () => ref
                      .read(clubsBackendProvider)!
                      .join(c.id, uid: uid, myName: name, clubName: c.name, kind: c.kind),
                  "Couldn't join. Check your internet.",
                ),
        ),
        const SizedBox(height: 12),
        Text(
          tr('Be kind. Chats disappear after 24 hours and links are not allowed.'),
          style: text.bodySmall,
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _chat(Club c, String me) {
    final text = Theme.of(context).textTheme;
    final hidden = ref.watch(hiddenPeopleProvider);
    final now = clock.now();
    final messages = [
      for (final m in ref.watch(clubMessagesProvider(c.id)).value ?? const <ClubMessage>[])
        if (!hidden.contains(m.uid) && !m.expired(now)) m,
    ];
    // Reading the chat clears its unread count.
    if (messages.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(clubSeenProvider.notifier).seen(c.id, messages.last.at);
      });
    }
    return Column(
      children: [
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: AppColors.primarySoft, borderRadius: BorderRadius.circular(12)),
          child: Row(
            children: [
              Icon(Icons.timer_outlined, size: 18, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(tr('Messages disappear after 24 hours. Links are not allowed.'), style: text.bodySmall),
              ),
            ],
          ),
        ),
        Expanded(
          child: messages.isEmpty
              ? Center(child: Text(tr('Say hello to the club!'), style: text.bodyLarge))
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  itemCount: messages.length,
                  itemBuilder: (_, i) {
                    final m = messages[messages.length - 1 - i];
                    if (m.challengeId case final id?) {
                      return GestureDetector(
                        onLongPress: () => _messageActions(c, m, me),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: ChallengeChatCard(clubId: c.id, challengeId: id, fallback: m.text),
                        ),
                      );
                    }
                    return _Bubble(message: m, mine: m.uid == me, onLongPress: () => _messageActions(c, m, me));
                  },
                ),
        ),
        if (!c.canChat(me))
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Icon(Icons.lock_outline_rounded, size: 18, color: AppColors.textMuted),
                  const SizedBox(width: 8),
                  Expanded(child: Text(tr('Only admins can send messages.'), style: text.bodyMedium)),
                ],
              ),
            ),
          )
        else
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 8, bottom: 4),
                      child: Text(_error!, style: text.bodySmall?.copyWith(color: AppColors.danger)),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _input,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: ClubLimits.message,
                          buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: InputDecoration(hintText: tr('Message the club')),
                          onChanged: (_) {
                            if (_error != null) setState(() => _error = null);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: tr('Send'),
                        iconSize: 26,
                        onPressed: _busy ? null : _send,
                        icon: const Icon(Icons.send_rounded),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.mine, required this.onLongPress});

  final ClubMessage message;
  final bool mine;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () {
          HapticFeedback.selectionClick();
          onLongPress();
        },
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: mine ? AppColors.primary : AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: mine ? null : Border.all(color: AppColors.stroke),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!mine) Text(message.name, style: text.labelMedium?.copyWith(color: AppColors.primary)),
              Text(message.text, style: text.bodyLarge?.copyWith(color: mine ? Colors.white : null)),
              Text(
                DateFormat('h:mm a').format(message.at),
                style: text.labelSmall?.copyWith(color: mine ? Colors.white70 : AppColors.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
