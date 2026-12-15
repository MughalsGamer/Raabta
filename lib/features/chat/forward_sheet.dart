import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/models.dart';
import '../../services/transfer/outbox.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

Future<void> showForwardSheet(BuildContext context, WidgetRef ref, Message message) async {
  final s = ref.read(currentSessionProvider);
  if (s == null) return;
  final chats = await s.chats.list();
  if (!context.mounted) return;
  final target = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      builder: (ctx, controller) => ListView(
        controller: controller,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Forward to…', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          ),
          for (final c in chats.where((c) => c.id != message.chatId))
            ListTile(
              leading: Avatar(name: c.title, size: 40, group: c.isGroup),
              title: Text(c.title),
              onTap: () => Navigator.pop(ctx, c.id),
            ),
        ],
      ),
    ),
  );
  if (target == null) return;
  try {
    await s.outbox.forward(message, target);
    if (context.mounted) showSnack(context, 'Forwarded');
  } on SendException catch (e) {
    if (context.mounted) showSnack(context, e.message, error: true);
  }
}
