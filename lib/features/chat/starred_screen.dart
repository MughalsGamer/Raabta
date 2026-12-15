import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import 'chat_screen.dart';

/// Every starred message, newest first. Tap to open its chat.
class StarredScreen extends ConsumerWidget {
  const StarredScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(starredProvider).valueOrNull ?? const <Message>[];
    final users = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u};
    final chats = {for (final c in ref.watch(chatListProvider).valueOrNull ?? const <Chat>[]) c.id: c};
    final s = ref.watch(currentSessionProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Starred messages')),
      body: list.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text('Long-press a message and tap ☆ to star it.', textAlign: TextAlign.center),
              ),
            )
          : ListView.separated(
              itemCount: list.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final m = list[i];
                final who = m.isOutgoing ? 'You' : (users[m.senderId]?.displayName ?? 'Friend');
                final where = chats[m.chatId]?.title;
                final text = m.media != null ? '${m.kind.name} · ${m.media!.fileName}' : (m.body ?? '');
                return ListTile(
                  leading: const Icon(Icons.star, color: Color(0xFFF2B01E)),
                  title: Text(where == null ? who : '$who › $where', maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: Text(formatStamp(m.createdAt), style: const TextStyle(fontSize: 11.5)),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: m.chatId))),
                  onLongPress: () => s?.messages.setStarred([m.id], false),
                );
              },
            ),
    );
  }
}
