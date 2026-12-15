import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../data/repositories/settings_repository.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../storage/storage_screen.dart';
import '../../services/platform/native_bridge.dart';
import '../chat/starred_screen.dart';
import 'invites_screen.dart';
import 'notifications_screen.dart';
import 'profile_screen.dart';
import 'reports_screen.dart';
import '../../core/phone.dart';
import 'safety_number_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _receipts = true;
  bool _isAdmin = false;
  bool _relay = true;
  int _retention = AppConfig.defaultRetentionDays;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final r = await s.settings.getBool(SettingsRepository.readReceipts);
    final relay = await s.settings.getBool(SettingsRepository.allowRelay);
    final ret = await s.settings.getInt(SettingsRepository.retentionDays, AppConfig.defaultRetentionDays);
    final admin = await ref.read(authServiceProvider).isAdmin(s.uid);
    if (mounted) {
      setState(() {
        _receipts = r;
        _relay = relay;
        _retention = ret;
        _isAdmin = admin;
      });
    }
  }

  Future<void> _editName(String current) async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final ctl = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit name'),
        content: TextField(controller: ctl, maxLength: 40, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await s.directory.updateMyName(name);
    } catch (_) {
      if (mounted) showSnack(context, 'Couldn\'t save name (check internet)', error: true);
    }
  }

  Future<void> _logout() async {
    final s = ref.read(currentSessionProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Logout?'),
        content: const Text(
            'Chats and media stay on this phone. Pending messages won\'t be sent until you log in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Logout')),
        ],
      ),
    );
    if (ok != true) return;
    await NativeBridge.stopKeepAlive();
    if (s != null) {
      await s.settings.setBool('member_${s.uid}', false);
      await s.presence.setBackgroundReachable(false);
      await s.presence.setForeground(false);
      ref.invalidate(sessionProvider(s.uid));
    }
    await ref.read(authServiceProvider).signOut();
  }

  Future<void> _blockedList(BuildContext context, List<UserProfile> users) async {
    final s = ref.read(currentSessionProvider);
    final blocked = users.where((u) => u.blocked).toList();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: blocked.isEmpty
            ? const Padding(padding: EdgeInsets.all(32), child: Text('Nobody is blocked'))
            : ListView(shrinkWrap: true, children: [
                for (final u in blocked)
                  ListTile(
                    leading: Avatar(name: u.displayName, size: 40, photoPath: u.photoPath),
                    title: Text(u.displayName),
                    trailing: TextButton(
                      onPressed: () async {
                        await s?.setBlocked(u.id, false);
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                      child: const Text('Unblock'),
                    ),
                  ),
              ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(currentSessionProvider);
    final users = ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[];
    final me = users.where((u) => u.id == s?.uid).firstOrNull;
    final pendingVerify = users.where((u) => u.id != s?.uid && (!u.verified || u.keyChanged)).length;
    final theme = ref.watch(themeModeProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), titleSpacing: 20),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Card(
            elevation: 0,
            child: ListTile(
              contentPadding: const EdgeInsets.all(14),
              leading: Avatar(name: me?.name ?? '?', size: 56, photoPath: me?.photoPath),
              title: Text(me?.name ?? '', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17)),
              subtitle: Text(
                [
                  if (me?.about?.isNotEmpty == true) me!.about!,
                  if (me?.phone != null) PhoneNumbers.pretty(me!.phone!),
                ].join('\n'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProfileScreen())),
            ),
          ),
          if (_isAdmin) ...[
            const SizedBox(height: 8),
            Card(
              elevation: 0,
              color: RaabtaColors.teal,
              child: ListTile(
                leading: const Icon(Icons.person_add_alt_1, color: Colors.white),
                title: const Text('Invite friends', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                subtitle: const Text('You are the admin — create codes for friends', style: TextStyle(color: Color(0xFFD6EBDC))),
                trailing: const Icon(Icons.chevron_right, color: Colors.white),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const InvitesScreen())),
              ),
            ),
            Card(
              elevation: 0,
              child: ListTile(
                leading: const Icon(Icons.flag_outlined),
                title: const Text('Reports'),
                subtitle: const Text('Things members reported to you'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReportsScreen())),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Card(
            elevation: 0,
            child: ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: const Text('Notifications & sounds'),
              subtitle: const Text('Message tone, call ringtone, receive when app is closed'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen())),
            ),
          ),
          Card(
            elevation: 0,
            child: ListTile(
              leading: const Icon(Icons.star_outline),
              title: const Text('Starred messages'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StarredScreen())),
            ),
          ),
          Card(
            elevation: 0,
            child: ListTile(
              leading: const Icon(Icons.block),
              title: const Text('Blocked contacts'),
              trailing: Text('${users.where((u) => u.blocked).length}'),
              onTap: () => _blockedList(context, users),
            ),
          ),
          _section('Privacy'),
          Card(
            elevation: 0,
            child: Column(children: [
              SwitchListTile(
                secondary: const Icon(Icons.done_all),
                title: const Text('Read receipts'),
                subtitle: const Text('If turned off, you won\'t see read receipts from others either'),
                value: _receipts,
                onChanged: (v) async {
                  setState(() => _receipts = v);
                  await s?.settings.setBool(SettingsRepository.readReceipts, v);
                },
              ),
              ListTile(
                leading: const Icon(Icons.verified_user_outlined),
                title: const Text('Verify safety numbers'),
                trailing: pendingVerify > 0
                    ? Chip(label: Text('$pendingVerify left'), backgroundColor: RaabtaColors.warnBg, labelStyle: const TextStyle(color: Color(0xFF8A3B22)))
                    : const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SafetyListScreen())),
              ),
            ]),
          ),
          _section('Appearance'),
          Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('System')),
                  ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                  ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                ],
                selected: {theme},
                onSelectionChanged: (v) => ref.read(themeModeProvider.notifier).set(v.first),
              ),
            ),
          ),
          _section('Connection & data'),
          Card(
            elevation: 0,
            child: Column(children: [
              SwitchListTile(
                secondary: const Icon(Icons.hub_outlined),
                title: const Text('Allow relay (TURN)'),
                subtitle: Text(AppConfig.hasTurn
                    ? 'Used when direct P2P fails. The relay can\'t read your data (encrypted).'
                    : 'No TURN server configured — some networks won\'t connect (see README)'),
                value: _relay,
                onChanged: (v) async {
                  setState(() => _relay = v);
                  await s?.settings.setBool(SettingsRepository.allowRelay, v);
                },
              ),
              ListTile(
                leading: const Icon(Icons.storage_outlined),
                title: const Text('Storage & transfers'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StorageScreen())),
              ),
              ListTile(
                leading: const Icon(Icons.auto_delete_outlined),
                title: const Text('Keep sent media'),
                subtitle: const Text('Your copy on this phone, after everyone received it'),
                trailing: DropdownButton<int>(
                  value: _retention,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Forever')),
                    DropdownMenuItem(value: 7, child: Text('7 days')),
                    DropdownMenuItem(value: 30, child: Text('30 days')),
                    DropdownMenuItem(value: 90, child: Text('90 days')),
                  ],
                  onChanged: (v) async {
                    if (v == null) return;
                    setState(() => _retention = v);
                    await s?.settings.set(SettingsRepository.retentionDays, '$v');
                  },
                ),
              ),
            ]),
          ),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: _logout,
            icon: const Icon(Icons.logout, color: RaabtaColors.danger),
            label: const Text('Logout', style: TextStyle(color: RaabtaColors.danger)),
          ),
          const SizedBox(height: 16),
          const Center(child: Text('RAABTA 1.0 · Har Dil Ka Rabta.', style: TextStyle(fontSize: 12))),
        ],
      ),
    );
  }

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 18, 6, 6),
        child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.7)),
      );
}
