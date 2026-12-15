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
import '../../services/rtc/peer_manager.dart';
import '../../services/transfer/outbox.dart';
import '../../state/providers.dart';
import '../../state/session.dart';
import '../../widgets/common.dart';
import '../contacts/contact_info_screen.dart';
import '../groups/group_info_screen.dart';
import '../settings/safety_number_screen.dart';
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
  final _recorder = AudioRecorder();
  RaabtaSession? _session;
  Chat? _chat;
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
    await s.openChat(widget.chatId);
    final chat = await s.chats.get(widget.chatId);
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
    for (final m in members) {
      if (m != s.uid) s.requestConnection(m);
    }
    if (mounted) {
      setState(() {
        _chat = chat;
        _members = members;
      });
    }
  }

  @override
  void dispose() {
    _session?.closeChat(widget.chatId);
    _typingSub?.cancel();
    _typingClear?.cancel();
    _recordTicker?.cancel();
    _recorder.dispose();
    _text.dispose();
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

  Future<void> _onLongPress(Message m) async {
    final s = _session;
    if (s == null) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          if (!m.deleted) ...[
            ListTile(leading: const Icon(Icons.reply), title: const Text('Reply'), onTap: () => Navigator.pop(ctx, 'reply')),
            ListTile(leading: const Icon(Icons.shortcut), title: const Text('Forward'), onTap: () => Navigator.pop(ctx, 'forward')),
            if (m.kind == MessageKind.text)
              ListTile(leading: const Icon(Icons.copy), title: const Text('Copy'), onTap: () => Navigator.pop(ctx, 'copy')),
            if (m.isOutgoing)
              ListTile(
                leading: const Icon(Icons.delete_forever_outlined, color: RaabtaColors.danger),
                title: const Text('Delete for everyone'),
                onTap: () => Navigator.pop(ctx, 'delete-all'),
              ),
          ],
          ListTile(
            leading: const Icon(Icons.delete_outline, color: RaabtaColors.danger),
            title: const Text('Delete for me'),
            onTap: () => Navigator.pop(ctx, 'delete'),
          ),
        ]),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'reply':
        setState(() => _replyTo = m);
      case 'forward':
        await showForwardSheet(context, ref, m);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: m.body ?? ''));
        if (mounted) showSnack(context, 'Copied');
      case 'delete':
        await s.messages.deleteLocal(m.id);
      case 'delete-all':
        await s.deleteForEveryone(m);
    }
  }

  void _call(bool video) {
    final s = _session;
    final peer = _chat?.peerId;
    if (s == null || peer == null) return;
    if (!s.presence.isReachable(peer)) {
      showSnack(context, 'Your friend seems offline — it will ring if their phone connects within 45 s');
    }
    s.calls.startCall(peer, withVideo: video);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(currentSessionProvider);
    final messagesAsync = ref.watch(chatMessagesProvider(widget.chatId));
    final users = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u};
    String nameOf(String id) => users[id]?.displayName ?? 'Friend';
    final presence = ref.watch(presenceProvider).valueOrNull ?? const {};
    final links = ref.watch(linkStatesProvider).valueOrNull ?? const {};
    final chat = _chat;
    final isGroup = chat?.isGroup ?? isGroupChatId(widget.chatId);
    final peer = chat?.peerId;
    final peerUser = peer == null ? null : users[peer];
    final cc = context.chatColors;

    final list = messagesAsync.valueOrNull ?? const <Message>[];
    final byId = {for (final m in list) m.id: m};
    if (s != null && !_markScheduled && list.any((m) => !m.isOutgoing && m.status != 'read' && m.kind != MessageKind.system)) {
      _markScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await s.markRead(widget.chatId);
        _markScheduled = false;
      });
    }

    String subtitle;
    if (_typingName != null) {
      subtitle = isGroup ? '$_typingName typing…' : 'typing…';
    } else if (isGroup) {
      final on = _others.where((m) => presence[m]?.online ?? false).length;
      subtitle = '${_members.length} members · $on online';
    } else if (peer != null && (presence[peer]?.online ?? false)) {
      subtitle = links[peer] == LinkState.connected ? 'online · direct P2P' : 'online · connecting…';
    } else {
      final last = peer == null ? 0 : (presence[peer]?.lastChanged ?? 0);
      subtitle = last > 0 ? 'last seen ${formatChatListTime(last)} ${formatTime(last)}' : 'offline';
    }

    return Scaffold(
      backgroundColor: cc.background,
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: () {
            if (isGroup) {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => GroupInfoScreen(chatId: widget.chatId)));
            } else if (peer != null) {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => ContactInfoScreen(peerId: peer)));
            }
          },
          child: Row(children: [
          Avatar(name: peerUser?.displayName ?? chat?.title ?? '…', size: 38, group: isGroup, photoPath: peerUser?.photoPath),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(peerUser?.displayName ?? chat?.title ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              Text(subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: _typingName != null ? Theme.of(context).colorScheme.primary : cc.meta)),
            ]),
          ),
        ]),
        ),
        actions: [
          if (!isGroup) ...[
            IconButton(tooltip: 'Video call', icon: const Icon(Icons.videocam_outlined), onPressed: () => _call(true)),
            IconButton(tooltip: 'Voice call', icon: const Icon(Icons.call_outlined), onPressed: () => _call(false)),
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'safety' && peer != null) {
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => SafetyNumberScreen(peerId: peer)));
                }
              },
              itemBuilder: (_) => const [PopupMenuItem(value: 'safety', child: Text('Verify safety number'))],
            ),
          ],
        ],
      ),
      body: Column(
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
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Container(
                      margin: const EdgeInsets.all(32),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: RaabtaColors.warnBg, borderRadius: BorderRadius.circular(10)),
                      child: const Text(
                        'Messages and files are end-to-end encrypted and saved only on your phones. No cloud copy.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: Color(0xFF8A3B22)),
                      ),
                    ),
                  )
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    itemCount: list.length,
                    itemBuilder: (context, i) {
                      final m = list[list.length - 1 - i];
                      final prev = i + 1 < list.length ? list[list.length - 2 - i] : null;
                      final showDay = prev == null || !_sameDay(prev.createdAt, m.createdAt);
                      final reply = m.replyToId == null ? null : byId[m.replyToId];
                      final senderName = m.isOutgoing ? 'You' : nameOf(m.senderId);
                      final replyName = reply == null ? null : (reply.isOutgoing ? 'You' : nameOf(reply.senderId));
                      return Column(children: [
                        if (showDay) _DayChip(ms: m.createdAt),
                        MessageBubble(
                          key: ValueKey(m.id),
                          message: m,
                          isGroup: isGroup,
                          senderName: senderName,
                          replyTo: reply,
                          replyToName: replyName,
                          onLongPress: () => _onLongPress(m),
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
                      ]);
                    },
                  ),
          ),
          if (_replyTo != null) _ReplyBar(message: _replyTo!, users: users, onClose: () => setState(() => _replyTo = null)),
          _composer(context),
        ],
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
              tooltip: 'Voice note bhejein',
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
            tooltip: hasText ? 'Bhejein' : 'Record voice note',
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
            Text('Reply: $name', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5, color: RaabtaColors.marigold)),
            Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: cc.meta)),
          ]),
        ),
        IconButton(tooltip: 'Reply cancel', icon: const Icon(Icons.close), onPressed: onClose),
      ]),
    );
  }
}
