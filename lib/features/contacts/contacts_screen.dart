import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/ids.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../chat/chat_screen.dart';
import '../groups/new_group_screen.dart';
import 'contact_info_screen.dart';
import 'new_chat_screen.dart';
import '../../core/phone.dart';

class ContactsScreen extends ConsumerWidget {
  const ContactsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final chatPeers = {
      for (final c in ref.watch(chatListProvider).valueOrNull ?? const <Chat>[])
        if (c.peerId != null) c.peerId!,
    };
    // Only people saved in my phone's contacts (or already chatting with me).
    final users = (ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[])
        .where((u) => u.id != s?.uid && (u.isContact || chatPeers.contains(u.id)))
        .toList();
    final presence = ref.watch(presenceProvider).valueOrNull ?? const {};
    users.sort((a, b) {
      final ao = presence[a.id]?.online ?? false;
      final bo = presence[b.id]?.online ?? false;
      if (ao != bo) return ao ? -1 : 1;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return Scaffold(
      appBar: AppBar(
        title: const Text('Friends'),
        titleSpacing: 20,
        actions: [
          IconButton(
            tooltip: 'Search / nayi chat',
            icon: const Icon(Icons.search),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewChatScreen())),
          ),
          IconButton(
            tooltip: 'Refresh phone contacts',
            icon: const Icon(Icons.sync),
            onPressed: () async {
              final ok = await s?.contacts.sync() ?? false;
              if (!ok && context.mounted) showSnack(context, 'Contacts permission denied', error: true);
            },
          ),
        ],
      ),
      body: ListView(
        children: [
          ListTile(
            leading: const CircleAvatar(backgroundColor: RaabtaColors.teal, child: Icon(Icons.group_add, color: Colors.white)),
            title: const Text('New group', style: TextStyle(fontWeight: FontWeight.w600)),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewGroupScreen())),
          ),
          const Divider(height: 1),
          if (users.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'No friends to show yet.\n\nSave your friends\' numbers in your phone\'s contacts, then tap ⟳ above. '
                'Only people in your contacts are shown here.',
                textAlign: TextAlign.center,
              ),
            ),
          for (final u in users)
            ListTile(
              leading: GestureDetector(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ContactInfoScreen(peerId: u.id))),
                child: Avatar(name: u.displayName, size: 46, photoPath: u.photoPath, online: presence[u.id]?.online ?? false),
              ),
              title: Row(children: [
                Flexible(child: Text(u.displayName, overflow: TextOverflow.ellipsis)),
                if (u.verified) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.verified_user, size: 16, color: RaabtaColors.readTick, semanticLabel: 'Verified'),
                ],
                if (u.keyChanged) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.warning_amber, size: 16, color: RaabtaColors.marigoldText, semanticLabel: 'Key changed'),
                ],
              ]),
              subtitle: Text(
                [
                  if (u.phone != null) PhoneNumbers.pretty(u.phone!),
                  _presenceText(presence[u.id]?.online ?? false, presence[u.id]?.lastChanged ?? 0),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                if (s == null) return;
                Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: dmChatId(s.uid, u.id))));
              },
              trailing: s == null
                  ? null
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: 'Voice call',
                        icon: const Icon(Icons.call_outlined),
                        onPressed: () => s.calls.startCall(u.id, withVideo: false),
                      ),
                      IconButton(
                        tooltip: 'Video call',
                        icon: const Icon(Icons.videocam_outlined),
                        onPressed: () => s.calls.startCall(u.id, withVideo: true),
                      ),
                    ]),
            ),
        ],
      ),
    );
  }

  String _presenceText(bool online, int last) {
    if (online) return 'online';
    if (last == 0) return 'offline';
    return 'last seen ${formatChatListTime(last)} ${formatTime(last)}';
  }
}
