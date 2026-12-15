import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../services/firebase/auth_service.dart';
import '../../services/platform/native_bridge.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Admin-only: create single-use invite codes and see which are used.
class InvitesScreen extends ConsumerStatefulWidget {
  const InvitesScreen({super.key});

  @override
  ConsumerState<InvitesScreen> createState() => _InvitesScreenState();
}

class _InvitesScreenState extends ConsumerState<InvitesScreen> {
  List<({String code, String? usedBy, int createdAt})> _invites = const [];
  bool _loading = true;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await ref.read(authServiceProvider).listInvites();
      if (mounted) setState(() => _invites = list);
    } catch (_) {
      if (mounted) showSnack(context, 'Couldn\'t load codes (check internet)', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    final uid = ref.read(currentSessionProvider)?.uid;
    if (uid == null) return;
    setState(() => _creating = true);
    try {
      final code = await ref.read(authServiceProvider).createInvite(uid);
      await Clipboard.setData(ClipboardData(text: code));
      await _load();
      if (mounted) await _share(code);
    } on AuthException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  static String _inviteText(String code) =>
      'Join me on Raabta — our private chat app.\n\n'
      '1. Install the Raabta app I send you\n'
      '2. Tap "Create a new account"\n'
      '3. Enter this invite code: $code\n\n'
      'The code works only once.';

  Future<void> _share(String code) async {
    final ok = await NativeBridge.shareText(_inviteText(code), subject: 'Raabta invite', title: 'Send invite code');
    if (!ok && mounted) showSnack(context, 'Code $code copied — paste it in WhatsApp/SMS to your friend');
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u.displayName};
    return Scaffold(
      appBar: AppBar(title: const Text('Invite friends')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Only people with your invite code can create an account. Create one code per friend and share it '
              '(WhatsApp, SMS…). Your friend enters it under "Create a new account". Each code works only once.',
              style: TextStyle(height: 1.45),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _creating ? null : _create,
              icon: _creating
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.person_add_alt_1),
              label: const Text('Create invite code'),
            ),
            const SizedBox(height: 24),
            const Text('Your codes', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            else if (_invites.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text('No codes created yet'))
            else
              for (final i in _invites)
                Card(
                  elevation: 0,
                  child: ListTile(
                    title: Text(i.code, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w600, letterSpacing: 1)),
                    subtitle: Text(
                      i.usedBy == null
                          ? 'Not used yet${i.createdAt > 0 ? ' · ${formatChatListTime(i.createdAt)}' : ''}'
                          : 'Used · ${names[i.usedBy] ?? 'member'}',
                    ),
                    trailing: i.usedBy == null
                        ? Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              tooltip: 'Copy',
                              icon: const Icon(Icons.copy),
                              onPressed: () async {
                                await Clipboard.setData(ClipboardData(text: i.code));
                                if (context.mounted) showSnack(context, '${i.code} copied');
                              },
                            ),
                            IconButton(tooltip: 'Share', icon: const Icon(Icons.share_outlined), onPressed: () => _share(i.code)),
                          ])
                        : const Icon(Icons.check_circle, color: RaabtaColors.online),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
