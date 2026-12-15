import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../core/phone.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../chat/chat_screen.dart';
import '../groups/new_group_screen.dart';
import '../settings/invites_screen.dart';

final _notOnAppProvider = FutureProvider.autoDispose<List<({String phone, String name})>>((ref) async {
  final s = ref.watch(currentSessionProvider);
  ref.watch(usersProvider); // refresh after a contacts sync
  if (s == null) return const [];
  return s.users.contactsNotOnApp();
});

final _isAdminProvider = FutureProvider.autoDispose<bool>((ref) async {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return false;
  return ref.read(authServiceProvider).isAdmin(s.uid);
});

/// WhatsApp-style "Select contact": RAABTA users from your phone book,
/// search by name or number, new group, invite.
class NewChatScreen extends ConsumerStatefulWidget {
  const NewChatScreen({super.key});

  @override
  ConsumerState<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends ConsumerState<NewChatScreen> {
  String _query = '';
  bool _searching = false;
  bool? _contactsAllowed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  Future<void> _sync() async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final ok = await s.contacts.sync();
    if (mounted) setState(() => _contactsAllowed = ok);
  }

  bool _matches(UserProfile u, String q) {
    if (q.isEmpty) return true;
    final lower = q.toLowerCase();
    if (u.displayName.toLowerCase().contains(lower) || u.name.toLowerCase().contains(lower)) return true;
    final digits = q.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length >= 3 && u.phone != null) {
      final norm = PhoneNumbers.normalize(q);
      if (norm != null && u.phone == norm) return true;
      final local = digits.startsWith('0') ? digits.substring(1) : digits;
      return u.phone!.contains(local);
    }
    return false;
  }

  void _open(String uid) {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => ChatScreen(chatId: dmChatId(s.uid, uid))));
  }

  Future<void> _invite(String name) async {
    final admin = ref.read(_isAdminProvider).valueOrNull ?? false;
    if (!admin) {
      await Clipboard.setData(const ClipboardData(
          text: 'Join me on RAABTA — our private chat app. Get an invite code from the group admin and tap "Create a new account".'));
      if (mounted) showSnack(context, 'Invite message copied. Only the admin can create codes.');
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const InvitesScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(currentSessionProvider);
    ref.watch(_isAdminProvider); // keep it loaded for the Invite buttons
    final presence = ref.watch(presenceProvider).valueOrNull ?? const {};
    // Privacy like WhatsApp: you only see members saved in your phone's
    // contacts (or people you already chat with). Anyone else shows up only
    // when you type their full number.
    final chatPeers = {
      for (final c in ref.watch(chatListProvider).valueOrNull ?? const <Chat>[])
        if (c.peerId != null) c.peerId!,
    };
    final typed = PhoneNumbers.normalize(_query);
    final everyone = (ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]).where((u) => u.id != s?.uid).toList();
    bool known(UserProfile u) => u.isContact || chatPeers.contains(u.id);
    final all = everyone.where(known).toList();
    final members = everyone
        .where((u) => known(u) ? _matches(u, _query) : (typed != null && u.phone == typed))
        .toList()
      ..sort((a, b) {
        // Saved contacts first, then by name.
        final ac = a.contactName != null ? 0 : 1;
        final bc = b.contactName != null ? 0 : 1;
        if (ac != bc) return ac - bc;
        return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
      });
    final notOnApp = (ref.watch(_notOnAppProvider).valueOrNull ?? const [])
        .where((c) =>
            _query.isEmpty ||
            c.name.toLowerCase().contains(_query.toLowerCase()) ||
            c.phone.contains(_query.replaceAll(RegExp(r'[^0-9]'), '').replaceFirst(RegExp(r'^0'), '')))
        .take(_query.isEmpty ? 30 : 100)
        .toList();
    final muted = Theme.of(context).brightness == Brightness.dark ? RaabtaColors.darkMuted : RaabtaColors.muted;
    final typedNumber = PhoneNumbers.normalize(_query);

    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search name or number…',
                  filled: false,
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              )
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Select contact'),
                Text('${all.length} contacts on RAABTA', style: TextStyle(fontSize: 12, color: muted)),
              ]),
        actions: [
          IconButton(
            tooltip: _searching ? 'Search band' : 'Search',
            icon: Icon(_searching ? Icons.close : Icons.search),
            onPressed: () => setState(() {
              _searching = !_searching;
              if (!_searching) _query = '';
            }),
          ),
          IconButton(tooltip: 'Contacts refresh', icon: const Icon(Icons.refresh), onPressed: _sync),
        ],
      ),
      body: ListView(
        children: [
          if (_query.isEmpty) ...[
            ListTile(
              leading: const CircleAvatar(backgroundColor: RaabtaColors.teal, child: Icon(Icons.group_add, color: Colors.white)),
              title: const Text('New group', style: TextStyle(fontWeight: FontWeight.w600)),
              onTap: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const NewGroupScreen())),
            ),
            ListTile(
              leading: const CircleAvatar(backgroundColor: RaabtaColors.teal, child: Icon(Icons.person_add_alt_1, color: Colors.white)),
              title: const Text('Invite a friend', style: TextStyle(fontWeight: FontWeight.w600)),
              onTap: () => _invite(''),
            ),
          ],
          if (_contactsAllowed == false)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: RaabtaColors.warnBg, borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                const Expanded(
                  child: Text(
                    'Allow contacts so your saved names show up. Contacts never leave your phone.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF8A3B22)),
                  ),
                ),
                TextButton(onPressed: _sync, child: const Text('Allow')),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
            child: Text('RAABTA PAR', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: muted, letterSpacing: 0.6)),
          ),
          if (members.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                typedNumber != null
                    ? 'No RAABTA account found for ${PhoneNumbers.pretty(typedNumber)}.'
                    : 'No results.',
                style: TextStyle(color: muted),
              ),
            ),
          for (final u in members)
            ListTile(
              leading: Avatar(name: u.displayName, size: 46, photoPath: u.photoPath, online: presence[u.id]?.online ?? false),
              title: Text(u.displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                u.about?.isNotEmpty == true ? u.about! : (u.phone != null ? PhoneNumbers.pretty(u.phone!) : ''),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _open(u.id),
            ),
          if (notOnApp.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Text('RAABTA PAR INVITE KAREIN',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: muted, letterSpacing: 0.6)),
            ),
            for (final c in notOnApp)
              ListTile(
                leading: Avatar(name: c.name, size: 46),
                title: Text(c.name),
                subtitle: Text(PhoneNumbers.pretty(c.phone)),
                trailing: TextButton(onPressed: () => _invite(c.name), child: const Text('Invite')),
              ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
