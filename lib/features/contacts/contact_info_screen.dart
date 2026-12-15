import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/phone.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../settings/safety_number_screen.dart';

/// Tapping a chat header (1:1), like WhatsApp › Contact info.
class ContactInfoScreen extends ConsumerWidget {
  const ContactInfoScreen({super.key, required this.peerId});
  final String peerId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final u = (ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]).where((x) => x.id == peerId).firstOrNull;
    final p = (ref.watch(presenceProvider).valueOrNull ?? const {})[peerId];
    final muted = Theme.of(context).brightness == Brightness.dark ? RaabtaColors.darkMuted : RaabtaColors.muted;
    if (u == null || s == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final status = (p?.online ?? false)
        ? 'online'
        : (p != null && p.lastChanged > 0)
            ? 'last seen ${formatChatListTime(p.lastChanged)} ${formatTime(p.lastChanged)}'
            : 'offline';
    return Scaffold(
      appBar: AppBar(title: const Text('Contact info')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 24),
        children: [
          Center(child: Avatar(name: u.displayName, size: 132, photoPath: u.photoPath)),
          const SizedBox(height: 14),
          Center(child: Text(u.displayName, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600))),
          if (u.phone != null)
            Center(child: Text(PhoneNumbers.pretty(u.phone!), style: TextStyle(fontSize: 15, color: muted))),
          if (u.contactName != null && u.contactName != u.name)
            Center(child: Text('~${u.name}', style: TextStyle(fontSize: 13, color: muted))),
          const SizedBox(height: 4),
          Center(child: Text(status, style: TextStyle(fontSize: 13, color: muted))),
          const SizedBox(height: 20),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            _action(context, Icons.call_outlined, 'Audio', () {
              Navigator.pop(context);
              s.calls.startCall(u.id, withVideo: false);
            }),
            const SizedBox(width: 16),
            _action(context, Icons.videocam_outlined, 'Video', () {
              Navigator.pop(context);
              s.calls.startCall(u.id, withVideo: true);
            }),
          ]),
          const SizedBox(height: 16),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(u.about?.isNotEmpty == true ? u.about! : 'Hey there! I am using RAABTA.'),
            subtitle: const Text('About'),
          ),
          ListTile(
            leading: Icon(u.verified ? Icons.verified_user : Icons.lock_outline,
                color: u.verified ? RaabtaColors.readTick : null),
            title: const Text('Encryption'),
            subtitle: Text(u.verified
                ? 'Safety number verified. Messages and calls are end-to-end encrypted.'
                : 'Messages and calls are end-to-end encrypted. Tap to verify the safety number.'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SafetyNumberScreen(peerId: u.id))),
          ),
        ],
      ),
    );
  }

  Widget _action(BuildContext context, IconData icon, String label, VoidCallback onTap) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(96, 68),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      onPressed: onTap,
      child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(icon), const SizedBox(height: 4), Text(label)]),
    );
  }
}
