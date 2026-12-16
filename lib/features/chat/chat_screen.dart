import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import '../../core/format.dart';
import '../../core/ids.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../services/platform/native_bridge.dart';
import '../../services/transfer/outbox.dart';
import '../../state/providers.dart';
import '../../state/session.dart';
import '../../widgets/common.dart';
import '../contacts/contact_info_screen.dart';
import '../groups/group_info_screen.dart';
import '../settings/safety_number_screen.dart';
import '../settings/tone_picker_screen.dart';
import 'chat_dialogs.dart';
import 'forward_sheet.dart';
import 'message_bubble.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key, required this.chatId});
  final String chatId;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _recorder = AudioRecorder();
  final Map<String, GlobalKey> _keys = {};
  RaabtaSession? _session;
  List<String> _members = const [];
  Message? _replyTo;
  bool _recording = false;
  DateTime? _recordStart;
  Timer? _recordTicker;
  Timer? _typingClear;
  String? _typingName;
  int _lastTypingSent = 0;
  bool _markScheduled = false;
  StreamSubscription? _typingSub;

  // Selection mode
  final Set<String> _selected = {};

  // Search mode
  bool _searching = false;
  final _searchText = TextEditingController();
  List<Message> _results = const [];
  int _resultIndex = 0;
  String? _highlightId;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
    _text.addListener(() => setState(() {}));
  }

  Future<void> _init() async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    _session = s;
    // 1:1 chats are created on first open (no empty chats for everyone).
    final dmPeer = peerFromDmChatId(widget.chatId, s.uid);
    if (dmPeer != null) {
      final u = await s.users.get(dmPeer);
      await s.chats.ensureDm(me: s.uid, peer: dmPeer, title: u?.name ?? 'Friend');
    }
    await s.openChat(widget.chatId);
    final members = await s.chats.members(widget.chatId);
    _typingSub = s.engine.typing.where((e) => e.chatId == widget.chatId).listen((e) async {
      final u = await s.users.get(e.peerId);
      if (!mounted) return;
      setState(() => _typingName = u?.displayName ?? 'Friend');
      _typingClear?.cancel();
      _typingClear = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _typingName = null);
      });
    });
    // Connect to everyone in this chat right away (fastest delivery).
    for (final m in members) {
      if (m != s.uid) s.requestConnection(m);
    }
    if (mounted) setState(() => _members = members);
  }

  @override
  void dispose() {
    _session?.closeChat(widget.chatId);
    _typingSub?.cancel();
    _typingClear?.cancel();
    _highlightTimer?.cancel();
    _recordTicker?.cancel();
    _recorder.dispose();
    _text.dispose();
    _searchText.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<String> get _others => _members.where((m) => m != _session?.uid).toList();

  void _onTyping() {
    final s = _session;
    if (s == null) return;
    final now = nowMs();
    if (now - _lastTypingSent < 3000) return;
    _lastTypingSent = now;
    for (final m in _others) {
      if (s.engine.isOpen(m)) s.engine.sendTyping(m, widget.chatId);
    }
  }

  // ---------------------------------------------------------------------------
  // Sending

  Future<void> _sendText() async {
    final s = _session;
    final text = _text.text;
    if (s == null || text.trim().isEmpty) return;
    _text.clear();
    final reply = _replyTo;
    setState(() => _replyTo = null);
    try {
      await s.outbox.sendText(widget.chatId, text, replyToId: reply?.id);
    } on SendException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    }
  }

  Future<void> _sendFile(String path, MessageKind kind, {int? durationMs, String? name}) async {
    final s = _session;
    if (s == null) return;
    final reply = _replyTo;
    setState(() => _replyTo = null);
    try {
      await s.outbox.sendFile(widget.chatId, path, kind: kind, replyToId: reply?.id, durationMs: durationMs, fileName: name);
    } on SendException catch (e) {
      if (mounted) showSnack(context, e.message, error: true);
    } catch (e) {
      if (mounted) showSnack(context, 'Could not send file: $e', error: true);
    }
  }

  Future<void> _attach() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          ListTile(leading: const Icon(Icons.photo_outlined), title: const Text('Photo from gallery'), onTap: () => Navigator.pop(ctx, 'photo')),
          ListTile(leading: const Icon(Icons.photo_camera_outlined), title: const Text('Camera'), onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(leading: const Icon(Icons.videocam_outlined), title: const Text('Video'), onTap: () => Navigator.pop(ctx, 'video')),
          ListTile(leading: const Icon(Icons.description_outlined), title: const Text('Document / PDF'), onTap: () => Navigator.pop(ctx, 'doc')),
          ListTile(leading: const Icon(Icons.audiotrack_outlined), title: const Text('Audio file'), onTap: () => Navigator.pop(ctx, 'audio')),
          ListTile(leading: const Icon(Icons.link), title: const Text('Call link'), onTap: () => Navigator.pop(ctx, 'calllink')),
          ListTile(leading: const Icon(Icons.event_outlined), title: const Text('Schedule call'), onTap: () => Navigator.pop(ctx, 'schedule')),
        ]),
      ),
    );
    if (choice == null) return;
    try {
      switch (choice) {
        case 'photo':
        case 'camera':
          final x = await ImagePicker().pickImage(
            source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
            imageQuality: 88,
            maxWidth: 2560,
          );
          if (x != null) await _sendFile(x.path, MessageKind.image, name: p.basename(x.path));
        case 'video':
          final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
          if (x != null) await _sendFile(x.path, MessageKind.video, name: p.basename(x.path));
        case 'doc':
          final r = await FilePicker.platform.pickFiles(type: FileType.any);
          final path = r?.files.single.path;
          if (path != null) await _sendFile(path, MessageKind.document, name: r!.files.single.name);
        case 'audio':
          final r = await FilePicker.platform.pickFiles(type: FileType.audio);
          final path = r?.files.single.path;
          if (path != null) await _sendFile(path, MessageKind.audio, name: r!.files.single.name);
        case 'calllink':
          await _menu('calllink');
        case 'schedule':
          await _menu('schedule');
      }
    } on PlatformException catch (e) {
      if (mounted) showSnack(context, 'Permission denied: ${e.message ?? e.code}', error: true);
    }
  }

  Future<void> _startRecording() async {
    final status = await Permission.microphone.request();
    if (!status.isGranted) {
      if (mounted) showSnack(context, 'Microphone permission needed (Settings › Apps › RAABTA)', error: true);
      return;
    }
    final dir = await getTemporaryDirectory();
    final path = p.join(dir.path, 'voice_${newId()}.m4a');
    await _recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100), path: path);
    setState(() {
      _recording = true;
      _recordStart = DateTime.now();
    });
    _recordTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _stopRecording({required bool send}) async {
    _recordTicker?.cancel();
    final start = _recordStart;
    final path = await _recorder.stop();
    setState(() {
      _recording = false;
      _recordStart = null;
    });
    if (path == null) return;
    final dur = start == null ? 0 : DateTime.now().difference(start).inMilliseconds;
    if (!send || dur < 800) {
      try {
        await File(path).delete();
      } catch (_) {}
      return;
    }
    await _sendFile(path, MessageKind.voice, durationMs: dur, name: 'Voice note.m4a');
    try {
      await File(path).delete(); // a copy now lives in app storage
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Reply, select, react, jump

  void _reply(Message m) {
    if (m.deleted || m.kind == MessageKind.system) return;
    setState(() {
      _replyTo = m;
      _selected.clear();
    });
    _focus.requestFocus();
  }

  void _toggleSelect(Message m) {
    if (m.kind == MessageKind.system) return;
    setState(() {
      if (!_selected.remove(m.id)) _selected.add(m.id);
    });
  }

  List<Message> _selectedMessages(List<Message> all) => all.where((m) => _selected.contains(m.id)).toList();

  Future<void> _react(Message m) async {
    final s = _session;
    if (s == null) return;
    final emoji = await pickReaction(context, current: m.reactions[s.uid]);
    if (emoji == null) return;
    setState(() => _selected.clear());
    await s.react(m, emoji);
  }

  Future<void> _showReactions(Message m, Map<String, UserProfile> users) async {
    final s = _session;
    if (s == null) return;
    final remove = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final e in m.reactions.entries)
            ListTile(
              leading: Text(e.value, style: const TextStyle(fontSize: 24)),
              title: Text(e.key == s.uid ? 'You' : (users[e.key]?.displayName ?? 'Friend')),
              subtitle: e.key == s.uid ? const Text('Tap to remove') : null,
              onTap: e.key == s.uid ? () => Navigator.pop(ctx, true) : null,
            ),
        ]),
      ),
    );
    if (remove == true) await s.react(m, m.reactions[s.uid] ?? '');
  }

  /// Scrolls to a message and flashes it (reply quote, search result).
  Future<void> _jumpTo(String id, List<Message> list) async {
    final idx = list.indexWhere((m) => m.id == id);
    if (idx < 0) {
      showSnack(context, 'That message is no longer on this phone');
      return;
    }
    final fromBottom = list.length - 1 - idx;
    for (var attempt = 0; attempt < 6; attempt++) {
      final ctx = _keys[id]?.currentContext;
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(ctx, alignment: 0.4, duration: const Duration(milliseconds: 300));
        break;
      }
      if (!_scroll.hasClients) break;
      final target = (fromBottom * 76.0).clamp(0.0, _scroll.position.maxScrollExtent).toDouble();
      await _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    if (!mounted) return;
    setState(() => _highlightId = id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _highlightId = null);
    });
  }

  Future<void> _runSearch(String q) async {
    final s = _session;
    if (s == null) return;
    final r = await s.messages.search(widget.chatId, q);
    if (!mounted) return;
    setState(() {
      _results = r;
      _resultIndex = 0;
    });
  }

  Future<void> _gotoResult(int delta, List<Message> list) async {
    if (_results.isEmpty) return;
    setState(() => _resultIndex = (_resultIndex + delta).clamp(0, _results.length - 1).toInt());
    await _jumpTo(_results[_resultIndex].id, list);
  }

  Future<void> _deleteSelected(List<Message> list) async {
    final s = _session;
    if (s == null) return;
    final sel = _selectedMessages(list);
    final allMine = sel.every((m) => m.isOutgoing && !m.deleted);
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(sel.length == 1 ? 'Delete message?' : 'Delete ${sel.length} messages?'),
        actions: [
          if (allMine) TextButton(onPressed: () => Navigator.pop(ctx, 'all'), child: const Text('Delete for everyone')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'me'), child: const Text('Delete for me')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ],
      ),
    );
    if (choice == null) return;
    for (final m in sel) {
      if (choice == 'all') {
        await s.deleteForEveryone(m);
      } else {
        await s.messages.deleteLocal(m.id);
      }
    }
    if (mounted) setState(() => _selected.clear());
  }

  // ---------------------------------------------------------------------------
  // Calls

  void _call(bool video, {String? peerOverride}) {
    final s = _session;
    final chat = ref.read(chatProvider(widget.chatId)).valueOrNull;
    final peer = peerOverride ?? chat?.peerId;
    if (s == null || peer == null) return;
    if (!s.presence.isReachable(peer)) {
      showSnack(context, 'Your friend seems offline — it will ring if their phone connects within 45 s');
    }
    s.calls.startCall(peer, withVideo: video);
  }

  void _joinCall(Message m) {
    final s = _session;
    if (s == null) return;
    final host = m.extra?['host'] as String?;
    final video = m.extra?['video'] == true;
    final chat = ref.read(chatProvider(widget.chatId)).valueOrNull;
    if (host != null && host != s.uid) {
      _call(video, peerOverride: host);
    } else if (chat != null && !chat.isGroup) {
      _call(video);
    } else {
      showSnack(context, 'Group calls are not available yet — call members one by one from their chats');
    }
  }

  // ---------------------------------------------------------------------------
  // 3-dot menu

  Future<void> _menu(String v) async {
    final s = _session;
    final chat = ref.read(chatProvider(widget.chatId)).valueOrNull;
    if (s == null || chat == null) return;
    final peer = chat.peerId;
    switch (v) {
      case 'info':
        _openInfo(chat);
      case 'search':
        setState(() {
          _searching = true;
          _selected.clear();
        });
      case 'select':
        final list = ref.read(chatMessagesProvider(widget.chatId)).valueOrNull ?? const <Message>[];
        final last = list.where((m) => m.kind != MessageKind.system).lastOrNull;
        if (last != null) setState(() => _selected.add(last.id));
        showSnack(context, 'Tap messages to select them');
      case 'mute':
        final until = await pickMute(context, chat);
        if (until != null) await s.chats.setMuted(chat.id, until);
      case 'disappear':
        final secs = await pickDisappearing(context, chat.disappearSecs);
        if (secs != null && secs != chat.disappearSecs) await s.setDisappearing(chat.id, secs);
      case 'theme':
        final theme = await pickChatTheme(context, chat.theme);
        if (theme != null) await s.chats.setTheme(chat.id, theme.isEmpty ? null : theme);
      case 'tone':
        final r = await Navigator.of(context).push<ToneChoice>(MaterialPageRoute(
          builder: (_) => TonePickerScreen(
            type: chat.isGroup ? ToneType.group : ToneType.message,
            title: 'Tone for ${chat.title}',
            currentUri: chat.toneUri,
            defaultLabel: 'Default (same as other chats)',
          ),
        ));
        if (r != null) {
          await s.chats.setTone(chat.id, r.uri);
          if (mounted) showSnack(context, 'Notification tone: ${r.title}');
        }
      case 'fav':
        await s.chats.setFavourite(chat.id, !chat.favourite);
        if (mounted) showSnack(context, chat.favourite ? 'Removed from favourites' : 'Added to favourites');
      case 'list':
        final name = await pickList(context, s, chat);
        if (name != null) await s.chats.setList(chat.id, name.isEmpty ? null : name);
      case 'export':
        final where = await s.exportChat(chat.id);
        if (!mounted) return;
        if (where == null) {
          showSnack(context, 'Couldn\'t export this chat', error: true);
        } else {
          showSnack(context, 'Saved to $where');
        }
      case 'close':
        Navigator.of(context).maybePop();
      case 'calllink':
        final video = await pickCallType(context, title: 'Send call link');
        if (video != null) {
          try {
            await s.sendCallLink(chat.id, video: video);
          } on SendException catch (e) {
            if (mounted) showSnack(context, e.message, error: true);
          }
        }
      case 'schedule':
        final plan = await pickSchedule(context);
        if (plan != null) {
          try {
            await s.scheduleCall(chat.id, title: plan.title, at: plan.at, video: plan.video);
            if (mounted) showSnack(context, 'Call scheduled — everyone gets a reminder at ${formatWhen(plan.at)}');
          } on SendException catch (e) {
            if (mounted) showSnack(context, e.message, error: true);
          }
        }
      case 'report':
        final r = await pickReport(context, canBlock: !chat.isGroup);
        if (r == null) return;
        try {
          await s.report(chat.id, reason: r.reason, includeMessages: r.includeMessages);
          if (r.block && peer != null) await s.setBlocked(peer, true);
          if (mounted) showSnack(context, 'Report sent to the admin');
        } catch (e) {
          if (mounted) showSnack(context, 'Couldn\'t send report: $e', error: true);
        }
      case 'block':
        if (peer == null) return;
        final blocked = (await s.users.get(peer))?.blocked ?? false;
        if (!mounted) return;
        final ok = await confirm(
          context,
          blocked ? 'Unblock ${chat.title}?' : 'Block ${chat.title}?',
          blocked
              ? 'They will be able to message and call you again.'
              : 'Blocked contacts can\'t message or call you, and you can\'t message them until you unblock.',
          action: blocked ? 'Unblock' : 'Block',
        );
        if (ok) await s.setBlocked(peer, !blocked);
      case 'clear':
        final keep = await confirmClear(context);
        if (keep != null) await s.clearChat(chat.id, keepStarred: keep);
      case 'delete':
        final ok = await confirm(context, 'Delete this chat?', 'Messages and media of this chat will be deleted from this phone.',
            action: 'Delete chat');
        if (ok) {
          await s.deleteChat(chat.id);
          if (mounted) Navigator.of(context).maybePop();
        }
      case 'safety':
        if (peer != null) {
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => SafetyNumberScreen(peerId: peer)));
        }
    }
  }

  void _openInfo(Chat chat) {
    if (chat.isGroup) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => GroupInfoScreen(chatId: widget.chatId)));
    } else if (chat.peerId != null) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ContactInfoScreen(peerId: chat.peerId!)));
    }
  }

  PopupMenuEntry<String> _item(String value, IconData icon, String label, {Color? color}) => PopupMenuItem(
        value: value,
        height: 44,
        child: Row(children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 14),
          Text(label, style: color == null ? null : TextStyle(color: color)),
        ]),
      );

  List<PopupMenuEntry<String>> _menuItems(Chat chat, bool blocked) => [
        _item('info', Icons.info_outline, chat.isGroup ? 'Group info' : 'Contact info'),
        _item('search', Icons.search, 'Search'),
        _item('select', Icons.check_box_outlined, 'Select messages'),
        _item('mute', chat.isMuted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined,
            chat.isMuted ? 'Unmute notifications' : 'Mute notifications'),
        _item('tone', Icons.music_note_outlined, 'Notification tone'),
        _item('disappear', Icons.timelapse, 'Disappearing messages'),
        _item('theme', Icons.palette_outlined, 'Chat theme'),
        _item('fav', chat.favourite ? Icons.favorite : Icons.favorite_border,
            chat.favourite ? 'Remove from favourites' : 'Add to favourites'),
        _item('list', Icons.list_alt_outlined, chat.listName == null ? 'Add to list' : 'List: ${chat.listName}'),
        _item('export', Icons.download_outlined, 'Export chat'),
        _item('close', Icons.cancel_outlined, 'Close chat'),
        const PopupMenuDivider(),
        _item('calllink', Icons.link, 'Send call link'),
        _item('schedule', Icons.event_outlined, 'Schedule call'),
        const PopupMenuDivider(),
        _item('report', Icons.thumb_down_alt_outlined, 'Report'),
        if (!chat.isGroup) _item('block', Icons.block, blocked ? 'Unblock' : 'Block'),
        if (!chat.isGroup) _item('safety', Icons.verified_user_outlined, 'Verify safety number'),
        _item('clear', Icons.remove_circle_outline, 'Clear chat'),
        _item('delete', Icons.delete_outline, 'Delete chat', color: RaabtaColors.danger),
      ];

  // ---------------------------------------------------------------------------
  // Build

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(currentSessionProvider);
    final messagesAsync = ref.watch(chatMessagesProvider(widget.chatId));
    final chat = ref.watch(chatProvider(widget.chatId)).valueOrNull;
    final users = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u};
    String nameOf(String id) => users[id]?.displayName ?? 'Friend';
    final presence = ref.watch(presenceProvider).valueOrNull ?? const {};
    final isGroup = chat?.isGroup ?? isGroupChatId(widget.chatId);
    final peer = chat?.peerId;
    final peerUser = peer == null ? null : users[peer];
    final blocked = peerUser?.blocked ?? false;
    final cc = context.chatColors;

    final list = messagesAsync.valueOrNull ?? const <Message>[];
    final byId = {for (final m in list) m.id: m};
    _selected.removeWhere((id) => !byId.containsKey(id));
    if (s != null && !_markScheduled && list.any((m) => !m.isOutgoing && m.status != 'read' && m.kind != MessageKind.system)) {
      _markScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await s.markRead(widget.chatId);
        _markScheduled = false;
      });
    }

    String subtitle;
    if (_typingName != null) {
      subtitle = isGroup ? '$_typingName is typing…' : 'typing…';
    } else if (isGroup) {
      final names = _members.where((m) => m != s?.uid).map(nameOf).take(6).join(', ');
      final on = _others.where((m) => presence[m]?.online ?? false).length;
      subtitle = on > 0 ? '$on online · You, $names' : 'You, $names';
    } else if (blocked) {
      subtitle = 'blocked';
    } else if (peer != null && (presence[peer]?.online ?? false)) {
      subtitle = 'online';
    } else {
      final last = peer == null ? 0 : (presence[peer]?.lastChanged ?? 0);
      subtitle = last > 0 ? formatLastSeen(last) : 'tap here for contact info';
    }

    final selecting = _selected.isNotEmpty;
    final sel = _selectedMessages(list);
    final title = chat?.title ?? peerUser?.displayName ?? '';

    PreferredSizeWidget appBar;
    if (selecting) {
      final one = sel.length == 1 ? sel.first : null;
      final allText = sel.every((m) => m.kind == MessageKind.text && !m.deleted);
      final allStarred = sel.every((m) => m.starred);
      appBar = AppBar(
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => setState(_selected.clear)),
        title: Text('${sel.length}'),
        actions: [
          if (one != null && !one.deleted) IconButton(tooltip: 'Reply', icon: const Icon(Icons.reply), onPressed: () => _reply(one)),
          if (one != null && !one.deleted)
            IconButton(tooltip: 'React', icon: const Icon(Icons.add_reaction_outlined), onPressed: () => _react(one)),
          IconButton(
            tooltip: allStarred ? 'Unstar' : 'Star',
            icon: Icon(allStarred ? Icons.star : Icons.star_border),
            onPressed: () async {
              await s?.messages.setStarred(sel.map((m) => m.id).toList(), !allStarred);
              setState(_selected.clear);
            },
          ),
          if (allText)
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy),
              onPressed: () async {
                final text = sel.length == 1
                    ? (sel.first.body ?? '')
                    : sel
                        .map((m) => '[${formatDateTime(m.createdAt)}] ${m.isOutgoing ? 'You' : nameOf(m.senderId)}: ${m.body ?? ''}')
                        .join('\n');
                await Clipboard.setData(ClipboardData(text: text));
                setState(_selected.clear);
                if (context.mounted) showSnack(context, 'Copied');
              },
            ),
          IconButton(
            tooltip: 'Forward',
            icon: const Icon(Icons.shortcut),
            onPressed: () async {
              final msgs = sel.where((m) => !m.deleted).toList();
              setState(_selected.clear);
              await showForwardSheet(context, ref, msgs);
            },
          ),
          IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: () => _deleteSelected(list)),
        ],
      );
    } else if (_searching) {
      appBar = AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => setState(() {
            _searching = false;
            _results = const [];
            _searchText.clear();
          }),
        ),
        titleSpacing: 0,
        title: TextField(
          controller: _searchText,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(hintText: 'Search…', filled: false, border: InputBorder.none),
          onChanged: _runSearch,
          onSubmitted: (_) => _gotoResult(0, list),
        ),
        actions: [
          if (_searchText.text.isNotEmpty)
            Center(
              child: Text(_results.isEmpty ? '0' : '${_resultIndex + 1}/${_results.length}', style: TextStyle(color: cc.meta)),
            ),
          IconButton(tooltip: 'Older', icon: const Icon(Icons.keyboard_arrow_up), onPressed: () => _gotoResult(1, list)),
          IconButton(tooltip: 'Newer', icon: const Icon(Icons.keyboard_arrow_down), onPressed: () => _gotoResult(-1, list)),
        ],
      );
    } else {
      appBar = AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: chat == null ? null : () => _openInfo(chat),
          child: Row(children: [
            Avatar(name: title.isEmpty ? '…' : title, size: 38, group: isGroup, photoPath: chat?.photoPath ?? peerUser?.photoPath),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text(title,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                  if (chat?.isMuted == true) ...[const SizedBox(width: 4), Icon(Icons.volume_off, size: 15, color: cc.meta)],
                ]),
                Text(subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: _typingName != null ? Theme.of(context).colorScheme.primary : cc.meta)),
              ]),
            ),
          ]),
        ),
        actions: [
          if (!isGroup && !blocked) ...[
            IconButton(tooltip: 'Video call', icon: const Icon(Icons.videocam_outlined), onPressed: () => _call(true)),
            IconButton(tooltip: 'Voice call', icon: const Icon(Icons.call_outlined), onPressed: () => _call(false)),
          ],
          if (chat != null) PopupMenuButton<String>(onSelected: _menu, itemBuilder: (_) => _menuItems(chat, blocked)),
        ],
      );
    }

    return PopScope(
      canPop: !selecting && !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          _selected.clear();
          _searching = false;
          _results = const [];
        });
      },
      child: Scaffold(
        backgroundColor: cc.background,
        appBar: appBar,
        body: Container(
          decoration: chatBackground(chat?.theme, cc.background),
          child: Column(
            children: [
              if (peerUser?.keyChanged == true)
                MaterialBanner(
                  backgroundColor: RaabtaColors.warnBg,
                  content: Text('${peerUser!.displayName}\'s security key has changed. New messages won\'t be sent until you verify it.',
                      style: const TextStyle(color: Color(0xFF8A3B22))),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SafetyNumberScreen(peerId: peer!))),
                      child: const Text('Verify'),
                    ),
                  ],
                ),
              if ((chat?.disappearSecs ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: _Pill(icon: Icons.timelapse, text: 'Disappearing messages: ${formatTimer(chat!.disappearSecs)}'),
                ),
              Expanded(
                child: list.isEmpty
                    ? Center(
                        child: Container(
                          margin: const EdgeInsets.all(32),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(color: RaabtaColors.warnBg, borderRadius: BorderRadius.circular(10)),
                          child: const Text(
                            '🔒 Messages and calls are end-to-end encrypted and saved only on your phones. No cloud copy.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, color: Color(0xFF8A3B22)),
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
                        itemCount: list.length,
                        itemBuilder: (context, i) {
                          final m = list[list.length - 1 - i];
                          final prev = i + 1 < list.length ? list[list.length - 2 - i] : null;
                          final showDay = prev == null || !_sameDay(prev.createdAt, m.createdAt);
                          final reply = m.replyToId == null ? null : byId[m.replyToId];
                          final senderName = m.isOutgoing ? 'You' : nameOf(m.senderId);
                          final replyName = reply == null ? null : (reply.isOutgoing ? 'You' : nameOf(reply.senderId));
                          final key = _keys.putIfAbsent(m.id, () => GlobalKey());
                          return Column(key: key, children: [
                            if (showDay) _DayChip(ms: m.createdAt),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: MessageBubble(
                                key: ValueKey(m.id),
                                message: m,
                                isGroup: isGroup,
                                senderName: senderName,
                                replyTo: reply,
                                replyToName: replyName,
                                selected: _selected.contains(m.id),
                                highlighted: _highlightId == m.id,
                                search: _searching ? _searchText.text : null,
                                onLongPress: () => _toggleSelect(m),
                                onTap: selecting ? () => _toggleSelect(m) : null,
                                onSwipeReply: selecting || blocked ? null : () => _reply(m),
                                onQuoteTap: m.replyToId == null ? null : () => _jumpTo(m.replyToId!, list),
                                onReactionsTap: () => _showReactions(m, users),
                                onJoinCall: _joinCall,
                                onPause: (msg, t) => s?.engine.pauseOutgoing(msg.id, t.peerId),
                                onResume: (msg, t) {
                                  if (s == null) return;
                                  if (t.direction == 'out') {
                                    s.engine.resumeOutgoing(msg.id, t.peerId);
                                  } else {
                                    s.engine.retryIncoming(msg.id, t.peerId);
                                  }
                                  s.requestConnection(t.peerId);
                                },
                              ),
                            ),
                          ]);
                        },
                      ),
              ),
              if (_replyTo != null) _ReplyBar(message: _replyTo!, users: users, onClose: () => setState(() => _replyTo = null)),
              if (blocked)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: OutlinedButton.icon(
                      onPressed: () => s?.setBlocked(peer!, false),
                      icon: const Icon(Icons.block),
                      label: const Text('You blocked this contact. Tap to unblock.'),
                    ),
                  ),
                )
              else
                _composer(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _composer(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final field = dark ? RaabtaColors.darkInBubble : Colors.white;
    if (_recording) {
      final secs = _recordStart == null ? 0 : DateTime.now().difference(_recordStart!).inSeconds;
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
          child: Row(children: [
            IconButton(
              tooltip: 'Cancel',
              icon: const Icon(Icons.delete_outline, color: RaabtaColors.danger),
              onPressed: () => _stopRecording(send: false),
            ),
            Expanded(
              child: Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(color: field, borderRadius: BorderRadius.circular(999)),
                child: Row(children: [
                  const Icon(Icons.fiber_manual_record, color: Color(0xFFD92D20), size: 14),
                  const SizedBox(width: 10),
                  Text(formatDuration(Duration(seconds: secs)), style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Recording… tap send to share', overflow: TextOverflow.ellipsis)),
                ]),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: 'Send voice note',
              style: IconButton.styleFrom(minimumSize: const Size(52, 52)),
              onPressed: () => _stopRecording(send: true),
              icon: const Icon(Icons.send),
            ),
          ]),
        ),
      );
    }
    final hasText = _text.text.trim().isNotEmpty;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(color: field, borderRadius: BorderRadius.circular(26)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                IconButton(tooltip: 'Attach', icon: const Icon(Icons.add), onPressed: _attach),
                Expanded(
                  child: TextField(
                    controller: _text,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 5,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => _onTyping(),
                    decoration: const InputDecoration(
                      hintText: 'Message',
                      filled: false,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
                if (!hasText)
                  IconButton(
                    tooltip: 'Camera',
                    icon: const Icon(Icons.photo_camera_outlined),
                    onPressed: () async {
                      final x = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 88, maxWidth: 2560);
                      if (x != null) await _sendFile(x.path, MessageKind.image, name: p.basename(x.path));
                    },
                  ),
              ]),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: hasText ? 'Send' : 'Record voice note',
            style: IconButton.styleFrom(minimumSize: const Size(52, 52)),
            onPressed: hasText ? _sendText : _startRecording,
            icon: Icon(hasText ? Icons.send : Icons.mic),
          ),
        ]),
      ),
    );
  }

  static bool _sameDay(int a, int b) {
    final x = DateTime.fromMillisecondsSinceEpoch(a);
    final y = DateTime.fromMillisecondsSinceEpoch(b);
    return x.year == y.year && x.month == y.month && x.day == y.day;
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final cc = context.chatColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: cc.inBubble, borderRadius: BorderRadius.circular(8)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: cc.meta),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(fontSize: 11.5, color: cc.meta)),
      ]),
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.ms});
  final int ms;

  @override
  Widget build(BuildContext context) {
    final label = formatChatListTime(ms);
    final text = label.contains(':') ? 'Today' : label;
    final cc = context.chatColors;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: cc.inBubble, borderRadius: BorderRadius.circular(8)),
      child: Text(text, style: TextStyle(fontSize: 11.5, color: cc.meta, fontWeight: FontWeight.w500)),
    );
  }
}

class _ReplyBar extends StatelessWidget {
  const _ReplyBar({required this.message, required this.users, required this.onClose});
  final Message message;
  final Map<String, UserProfile> users;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final cc = context.chatColors;
    final name = message.isOutgoing ? 'You' : (users[message.senderId]?.displayName ?? 'Friend');
    final text = message.kind == MessageKind.text ? (message.body ?? '') : (message.media?.fileName ?? message.kind.name);
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 0),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: cc.inBubble,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
        border: const Border(left: BorderSide(color: RaabtaColors.marigold, width: 3)),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Replying to $name', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5, color: RaabtaColors.teal)),
            Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: cc.meta)),
          ]),
        ),
        IconButton(tooltip: 'Cancel reply', icon: const Icon(Icons.close), onPressed: onClose),
      ]),
    );
  }
}
