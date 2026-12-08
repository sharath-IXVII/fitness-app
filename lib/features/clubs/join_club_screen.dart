import '../../core/i18n/i18n.dart';
import '../../core/errors.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../core/widgets/gradient_button.dart';
import '../../core/widgets/page_background.dart';
import '../friends/friends_backend.dart' show FriendsFailure;
import 'clubs_providers.dart';

/// An invite link opened before the user could see it (signed out, still
/// onboarding). Opened once they reach home.
String? pendingClubCode;

/// The link people tap to join a club, like a Telegram group link.
String clubInviteLink(String code) => 'https://fittarc.in/join/$code';

/// Opened from an invite link: finds the club and shows it with Join.
class JoinClubScreen extends ConsumerStatefulWidget {
  const JoinClubScreen({super.key, required this.code});

  final String code;

  @override
  ConsumerState<JoinClubScreen> createState() => _JoinClubScreenState();
}

class _JoinClubScreenState extends ConsumerState<JoinClubScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    pendingClubCode = null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  Future<void> _open() async {
    final b = ref.read(clubsBackendProvider);
    if (b == null) return setState(() => _error = tr('Sign in with Google to join clubs.'));
    try {
      final club = await b.findByCode(widget.code);
      if (!mounted) return;
      context.go(Routes.home);
      context.push(Routes.club, extra: club.id);
    } on FriendsFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e, tr("Couldn't open the club. Check your internet.")));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Join club'))),
    body: PageBackground(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: _error == null
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, style: Theme.of(context).textTheme.bodyLarge, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    GradientButton(label: tr('Go home'), onPressed: () => context.go(Routes.home)),
                  ],
                ),
        ),
      ),
    ),
  );
}
