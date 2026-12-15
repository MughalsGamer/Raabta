import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/models.dart';
import '../../services/transfer/outbox.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Forward one or more messages to a chat or a contact.
Future<void> showForwardSheet(BuildContext context, WidgetRef ref, List<Message> messages) async {
  final s = ref.read(currentSessionProvider);
  if (s == null || messages.isEmpty) return;
  final chats = await s.chats.list();
  final chatPeers = chats.where((c) => !c.isGroup).map((c) => c.peerId).toSet();
  final contacts = (await s.users.all())
      .where((u) => u.id != s.uid && u.isContact && !u.blocked && !chatPeers.contains(u.id))
      .toList();
  if (!context.mounted) return;
  final from = messages.first.chatId;
  final target = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      builder: (ctx, controller) => ListView(
        controller: controller,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(messages.length == 1 ? 'Forward to…' : 'Forward ${messages.length} messages to…',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          ),
          for (final c in chats.where((c) => c.id != from))
            ListTile(
              leading: Avatar(name: c.title, size: 40, group: c.isGroup, photoPath: c.photoPath),
              title: Text(c.title),
              onTap: () => Navigator.pop(ctx, c.id),
            ),
          if (contacts.isNotEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Text('Contacts', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
          for (final u in contacts)
            ListTile(
              leading: Avatar(name: u.displayName, size: 40, photoPath: u.photoPath),
              title: Text(u.displayName),
              onTap: () => Navigator.pop(ctx, 'user:${u.id}'),
            ),
        ],
      ),
    ),
  );
  if (target == null) return;
  try {
    var chatId = target;
    if (target.startsWith('user:')) {
      final peer = target.substring(5);
      final u = await s.users.get(peer);
      chatId = await s.chats.ensureDm(me: s.uid, peer: peer, title: u?.name ?? 'Friend');
    }
    final sorted = [...messages]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (final m in sorted) {
      if (m.deleted || m.kind == MessageKind.system) continue;
      await s.outbox.forward(m, chatId);
    }
    if (context.mounted) showSnack(context, 'Forwarded');
  } on SendException catch (e) {
    if (context.mounted) showSnack(context, e.message, error: true);
  }
}
