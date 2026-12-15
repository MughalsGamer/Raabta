import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../chat/chat_screen.dart';

class NewGroupScreen extends ConsumerStatefulWidget {
  const NewGroupScreen({super.key});

  @override
  ConsumerState<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends ConsumerState<NewGroupScreen> {
  final _name = TextEditingController();
  final Set<String> _selected = {};
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final name = _name.text.trim();
    if (name.isEmpty || _selected.isEmpty) {
      showSnack(context, 'Enter a group name and pick at least one friend', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      final chatId = await s.directory.createGroup(name, _selected.toList());
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chatId)));
    } catch (e) {
      if (mounted) showSnack(context, 'Couldn\'t create group (check internet)', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(currentSessionProvider);
    final chatPeers = {
      for (final c in ref.watch(chatListProvider).valueOrNull ?? const <Chat>[])
        if (c.peerId != null) c.peerId!,
    };
    final users = (ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[])
        .where((u) => u.id != s?.uid && !u.blocked && (u.isContact || chatPeers.contains(u.id)))
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('New group')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _name,
            maxLength: 50,
            decoration: const InputDecoration(labelText: 'Group name', hintText: 'e.g. Yaaran-e-Raabta'),
          ),
          const SizedBox(height: 8),
          const Text('Members', style: TextStyle(fontWeight: FontWeight.w600)),
          for (final u in users)
            CheckboxListTile(
              value: _selected.contains(u.id),
              onChanged: (v) => setState(() => v == true ? _selected.add(u.id) : _selected.remove(u.id)),
              secondary: Avatar(name: u.displayName, size: 40, photoPath: u.photoPath),
              title: Text(u.displayName),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _create,
            child: _busy ? const CircularProgressIndicator() : Text('Create group (${_selected.length + 1} people)'),
          ),
          const SizedBox(height: 8),
          const Text(
            'Only the group name and member list are stored on Firebase. Messages and files go phone-to-phone to each member.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }
}
