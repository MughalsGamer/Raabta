import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/brand.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import '../chat/chat_screen.dart';
import '../chat/starred_screen.dart';
import '../contacts/new_chat_screen.dart';
import '../groups/new_group_screen.dart';
import '../settings/profile_screen.dart';


class ChatListScreen extends ConsumerStatefulWidget {
  const ChatListScreen({super.key});

  @override
  ConsumerState<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends ConsumerState<ChatListScreen> {
  /// 'all' | 'unread' | 'fav' | 'groups' | 'list:<name>'
  String _filter = 'all';
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final chats = ref.watch(chatListProvider).valueOrNull ?? const <Chat>[];
    final presence = ref.watch(presenceProvider).valueOrNull ?? const {};
    final me = ref.watch(currentSessionProvider)?.uid;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? RaabtaColors.darkMuted : RaabtaColors.muted;

    final users = ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[];
    final contacts = users.where((u) => u.id != me && (u.isContact || chats.any((c) => c.peerId == u.id))).toList();
    final friends = contacts.length;
    final online = contacts.where((u) => presence[u.id]?.online ?? false).length;
    final lists = {for (final c in chats) if (c.listName != null) c.listName!}.toList()..sort();
    if (_filter.startsWith('list:') && !lists.contains(_filter.substring(5))) _filter = 'all';

    final visible = chats.where((c) {
      if (_filter == 'unread' && c.unread == 0) return false;
      if (_filter == 'fav' && !c.favourite) return false;
      if (_filter == 'groups' && !c.isGroup) return false;
      if (_filter.startsWith('list:') && c.listName != _filter.substring(5)) return false;
      if (_query.isNotEmpty && !c.title.toLowerCase().contains(_query.toLowerCase())) return false;
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        title: const RaabtaWordmark(size: 22),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              final page = switch (v) {
                'group' => const NewGroupScreen() as Widget,
                'profile' => const ProfileScreen(),
                'starred' => const StarredScreen(),
                _ => const NewChatScreen(),
              };
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'group', child: Text('New group')),
              PopupMenuItem(value: 'chat', child: Text('New chat')),
              PopupMenuItem(value: 'starred', child: Text('Starred messages')),
              PopupMenuItem(value: 'profile', child: Text('Profile')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'New chat',
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewChatScreen())),
        child: const Icon(Icons.add_comment_outlined),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: 'Search',
                prefixIcon: const Icon(Icons.search, size: 20),
                fillColor: dark ? RaabtaColors.darkInBubble : const Color(0xFFF1EFE9),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(999), borderSide: BorderSide.none),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                for (final f in ['all', 'unread', 'fav', 'groups', for (final l in lists) 'list:$l'])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(switch (f) {
                        'all' => 'All',
                        'unread' => 'Unread',
                        'fav' => 'Favourites',
                        'groups' => 'Groups',
                        _ => f.substring(5),
                      }),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: dark ? RaabtaColors.darkInBubble : RaabtaColors.warnBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(children: [
              Icon(Icons.circle, size: 10, color: online > 0 ? RaabtaColors.online : muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$online / $friends friends online',
                  style: TextStyle(fontSize: 12.5, color: dark ? RaabtaColors.darkInk : const Color(0xFF8A3B22)),
                ),
              ),
            ]),
          ),
          Expanded(
            child: visible.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        chats.isEmpty
                            ? 'No chats yet. Tap (+) below to pick a contact.'
                            : _filter == 'fav'
                                ? 'No favourites yet. Open a chat › ⋮ › Add to favourites.'
                            : 'Nothing found',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: muted),
                      ),
                    ),
                  )
                : ListView.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, i) {
                      final c = visible[i];
                      final isOnline = !c.isGroup && (presence[c.peerId]?.online ?? false);
                      return _ChatTile(chat: c, online: isOnline);
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({required this.chat, required this.online});
  final Chat chat;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? RaabtaColors.darkMuted : RaabtaColors.muted;
    final accent = Theme.of(context).colorScheme.primary;
    return InkWell(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id))),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        child: Row(
          children: [
            Avatar(name: chat.title, size: 50, online: online, group: chat.isGroup, photoPath: chat.photoPath),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15.5)),
                    ),
                    if (chat.lastMessageAt > 0)
                      Text(formatChatListTime(chat.lastMessageAt),
                          style: TextStyle(fontSize: 12, color: chat.unread > 0 ? accent : muted)),
                  ]),
                  const SizedBox(height: 3),
                  Row(children: [
                    if (chat.lastOutgoing && chat.lastStatus != null) ...[
                      StatusTicks(status: chat.lastStatus!, size: 15),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        chat.lastPreview ?? (chat.isGroup ? 'Group created' : 'Say hi'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, color: muted),
                      ),
                    ),
                    if (chat.isMuted) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.volume_off, size: 16, color: muted),
                    ],
                    if (chat.favourite) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.favorite, size: 14, color: muted),
                    ],
                    if (chat.unread > 0) ...[
                      const SizedBox(width: 4),
                      Container(
                        constraints: const BoxConstraints(minWidth: 20),
                        height: 20,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: chat.isMuted ? muted : accent, borderRadius: BorderRadius.circular(999)),
                        child: Text('${chat.unread}',
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.onPrimary, fontSize: 11.5, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
