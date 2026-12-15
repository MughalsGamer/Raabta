import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/ids.dart';
import '../../core/phone.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../contacts/contact_info_screen.dart';
import '../media/crop_screen.dart';

final _membersProvider = FutureProvider.autoDispose.family<List<String>, String>((ref, chatId) async {
  final s = ref.watch(currentSessionProvider);
  ref.watch(chatListProvider); // refresh when chats/members change
  if (s == null) return const [];
  return s.chats.members(chatId);
});

/// Group info: name, members, add members, leave (like WhatsApp).
class GroupInfoScreen extends ConsumerWidget {
  const GroupInfoScreen({super.key, required this.chatId});
  final String chatId;

  Future<void> _rename(BuildContext context, WidgetRef ref, String current) async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final ctl = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Group name'),
        content: TextField(controller: ctl, maxLength: 50, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await s.directory.renameGroup(groupIdFromChatId(chatId), name);
    } catch (_) {
      if (context.mounted) showSnack(context, 'Couldn\'t rename (check internet)', error: true);
    }
  }

  Future<void> _addMembers(BuildContext context, WidgetRef ref, List<String> current) async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final candidates = (await s.users.all())
        .where((u) => u.id != s.uid && !current.contains(u.id) && u.isContact && !u.blocked)
        .toList();
    if (!context.mounted) return;
    if (candidates.isEmpty) {
      showSnack(context, 'Everyone in your contacts is already in the group');
      return;
    }
    final picked = <String>{};
    final ok = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Add members', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final u in candidates)
                  CheckboxListTile(
                    value: picked.contains(u.id),
                    onChanged: (v) => setSheet(() => v == true ? picked.add(u.id) : picked.remove(u.id)),
                    secondary: Avatar(name: u.displayName, size: 40, photoPath: u.photoPath),
                    title: Text(u.displayName),
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
            ),
          ]),
        ),
      ),
    );
    if (ok != true || picked.isEmpty) return;
    try {
      await s.directory.addGroupMembers(groupIdFromChatId(chatId), picked.toList());
      if (context.mounted) showSnack(context, '${picked.length} member(s) added');
    } catch (_) {
      if (context.mounted) showSnack(context, 'Couldn\'t add (check internet)', error: true);
    }
  }

  Future<void> _photo(BuildContext context, WidgetRef ref, Chat? chat) async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(
              leading: const Icon(Icons.photo_outlined), title: const Text('Gallery'), onTap: () => Navigator.pop(ctx, 'gallery')),
          if (chat?.photoPath != null)
            ListTile(
              leading: const Icon(Icons.delete_outline, color: RaabtaColors.danger),
              title: const Text('Remove photo'),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
        ]),
      ),
    );
    if (choice == null || !context.mounted) return;
    try {
      if (choice == 'remove') {
        await s.avatars.removeGroupPhoto(chatId);
        return;
      }
      final bytes = await pickAndCropPhoto(context,
          source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery, title: 'Group photo');
      if (bytes == null) return;
      await s.avatars.setGroupPhotoBytes(chatId, bytes);
      if (context.mounted) showSnack(context, 'Group photo updated — members get it when they connect');
    } catch (e) {
      if (context.mounted) showSnack(context, 'Couldn\'t set group photo: $e', error: true);
    }
  }

  Future<void> _leave(BuildContext context, WidgetRef ref) async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Exit group?'),
        content: const Text('Old messages stay on your phone; you won\'t get new ones.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Exit')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await s.leaveGroup(chatId);
      if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (_) {
      if (context.mounted) showSnack(context, 'Couldn\'t exit group (check internet)', error: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final chat = ref.watch(chatProvider(chatId)).valueOrNull;
    final memberIds = ref.watch(_membersProvider(chatId)).valueOrNull ?? const <String>[];
    final users = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u};
    final presence = ref.watch(presenceProvider).valueOrNull ?? const {};
    final muted = Theme.of(context).brightness == Brightness.dark ? RaabtaColors.darkMuted : RaabtaColors.muted;
    final iAmIn = s != null && memberIds.contains(s.uid);

    return Scaffold(
      appBar: AppBar(title: const Text('Group info')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 24),
        children: [
          Center(
            child: GestureDetector(
              onTap: iAmIn ? () => _photo(context, ref, chat) : null,
              child: Stack(children: [
                Avatar(name: chat?.title ?? 'Group', size: 120, group: true, photoPath: chat?.photoPath),
                if (iAmIn)
                  const Positioned(
                    right: 0,
                    bottom: 0,
                    child: CircleAvatar(
                      radius: 20,
                      backgroundColor: RaabtaColors.teal,
                      child: Icon(Icons.photo_camera, color: Colors.white, size: 20),
                    ),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(chat?.title ?? '', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              if (iAmIn)
                IconButton(
                  tooltip: 'Edit name',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () => _rename(context, ref, chat?.title ?? ''),
                ),
            ]),
          ),
          Center(child: Text('Group · ${memberIds.length} members', style: TextStyle(color: muted))),
          const SizedBox(height: 16),
          const Divider(),
          if (iAmIn)
            ListTile(
              leading: const CircleAvatar(backgroundColor: RaabtaColors.teal, child: Icon(Icons.person_add, color: Colors.white)),
              title: const Text('Add members'),
              onTap: () => _addMembers(context, ref, memberIds),
            ),
          for (final id in memberIds)
            Builder(builder: (context) {
              final u = users[id];
              final isMe = id == s?.uid;
              final name = isMe ? 'You' : (u?.displayName ?? 'Member');
              return ListTile(
                leading: Avatar(name: name, size: 44, photoPath: u?.photoPath, online: !isMe && (presence[id]?.online ?? false)),
                title: Text(name),
                subtitle: Text(
                  u?.about?.isNotEmpty == true ? u!.about! : (u?.phone != null ? PhoneNumbers.pretty(u!.phone!) : ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: isMe
                    ? null
                    : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ContactInfoScreen(peerId: id))),
              );
            }),
          const Divider(),
          if (iAmIn)
            ListTile(
              leading: const Icon(Icons.logout, color: RaabtaColors.danger),
              title: const Text('Exit group', style: TextStyle(color: RaabtaColors.danger)),
              onTap: () => _leave(context, ref),
            ),
        ],
      ),
    );
  }
}
