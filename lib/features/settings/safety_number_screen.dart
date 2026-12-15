import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../services/security/identity_service.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

class SafetyListScreen extends ConsumerWidget {
  const SafetyListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final users = (ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]).where((u) => u.id != s?.uid).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Safety numbers')),
      body: ListView(children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Compare the safety number with each friend in person. If both phones show the same number, mark it "Verified" — '
            'this proves nobody (including Firebase) is listening in between.',
          ),
        ),
        for (final u in users)
          ListTile(
            leading: Avatar(name: u.displayName, size: 42, photoPath: u.photoPath),
            title: Text(u.displayName),
            subtitle: Text(u.keyChanged ? 'Key changed — verify again' : (u.verified ? 'Verified' : 'Not verified')),
            trailing: Icon(
              u.keyChanged ? Icons.warning_amber : (u.verified ? Icons.verified_user : Icons.chevron_right),
              color: u.keyChanged ? RaabtaColors.marigoldText : (u.verified ? RaabtaColors.readTick : null),
            ),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SafetyNumberScreen(peerId: u.id))),
          ),
      ]),
    );
  }
}

class SafetyNumberScreen extends ConsumerWidget {
  const SafetyNumberScreen({super.key, required this.peerId});
  final String peerId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final users = ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[];
    final peer = users.where((u) => u.id == peerId).firstOrNull;
    if (s == null || peer == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    }
    final theirKey = peer.keyChanged ? peer.pendingSignPub : peer.signPub;
    final number = theirKey == null
        ? null
        : IdentityService.safetyNumber(s.uid, s.identity.publicKeyB64, peer.id, theirKey);
    return Scaffold(
      appBar: AppBar(title: Text(peer.displayName)),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (peer.keyChanged)
          Container(
            padding: const EdgeInsets.all(14),
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(color: RaabtaColors.warnBg, borderRadius: BorderRadius.circular(12)),
            child: Text(
              '${peer.name}\'s security key has changed. This happens with a new phone or a reinstall. '
              'Accept the new key only after comparing the number.',
              style: const TextStyle(color: Color(0xFF8A3B22)),
            ),
          ),
        const Text('Safety number', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            number ?? 'Friend\'s key not received yet',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20, fontFamily: 'monospace', letterSpacing: 1.5, height: 1.7),
          ),
        ),
        const SizedBox(height: 12),
        Text('${peer.name}\'s phone must show exactly the same number.', textAlign: TextAlign.center),
        const SizedBox(height: 24),
        if (peer.keyChanged)
          FilledButton(
            onPressed: () async {
              await s.users.acceptNewKey(peer.id);
              await s.users.setVerified(peer.id, true);
              s.peers.ensureConnected(peer.id);
            },
            child: const Text('Numbers match — accept new key'),
          )
        else
          FilledButton.tonal(
            onPressed: number == null ? null : () => s.users.setVerified(peer.id, !peer.verified),
            child: Text(peer.verified ? 'Remove verification' : 'Numbers match — mark as verified'),
          ),
      ]),
    );
  }
}
