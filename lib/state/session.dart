import 'dart:async';
import 'dart:io';

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/config.dart';
import '../core/format.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/db/app_database.dart';
import '../data/models/models.dart';
import '../data/repositories/chat_repository.dart';
import '../data/repositories/message_repository.dart';
import '../data/repositories/settings_repository.dart';
import '../data/repositories/transfer_repository.dart';
import '../data/repositories/user_repository.dart';
import '../services/firebase/directory_service.dart';
import '../services/firebase/presence_service.dart';
import '../services/firebase/push_service.dart';
import '../services/firebase/signaling_service.dart';
import '../services/notify/notification_service.dart';
import '../services/platform/native_bridge.dart';
import '../services/platform/contacts_service.dart';
import '../services/platform/media_store.dart';
import '../services/profile/avatar_service.dart';
import '../services/rtc/call_service.dart';
import '../services/rtc/peer_manager.dart';
import '../services/security/identity_service.dart';
import '../services/transfer/outbox.dart';
import '../services/transfer/protocol.dart';
import '../services/transfer/transfer_engine.dart';

/// Everything that exists while a member is signed in. Built once per login,
/// disposed on logout. Start-up order matters and is documented inline.
class RaabtaSession {
  RaabtaSession._({
    required this.uid,
    required this.db,
    required this.users,
    required this.chats,
    required this.messages,
    required this.transfers,
    required this.settings,
    required this.store,
    required this.identity,
    required this.presence,
    required this.directory,
    required this.signaling,
    required this.push,
    required this.engine,
    required this.peers,
    required this.outbox,
    required this.calls,
    required this.avatars,
    required this.contacts,
    required this.notifications,
  });

  final String uid;
  final AppDatabase db;
  final UserRepository users;
  final ChatRepository chats;
  final MessageRepository messages;
  final TransferRepository transfers;
  final SettingsRepository settings;
  final MediaStore store;
  final IdentityService identity;
  final PresenceService presence;
  final DirectoryService directory;
  final SignalingService signaling;
  final PushService push;
  final TransferEngine engine;
  final PeerManager peers;
  final Outbox outbox;
  final CallService calls;
  final AvatarService avatars;
  final ContactsSync contacts;
  final NotificationService notifications;

  /// The running session (one per process); used by app-wide hooks such as
  /// the lifecycle watcher in main.dart.
  static RaabtaSession? active;
  bool _foreground = true;
  bool get isForeground => _foreground;

  /// Chat currently on screen (no unread bump, auto read receipts).
  String? openChatId;
  final Map<String, int> _wakeSentAt = {};
  Timer? _maintenance;
  Timer? _disappearTimer;
  StreamSubscription? _eventSub;

  static Future<RaabtaSession> start(String uid, AppDatabase db) async {
    final rtdb = FirebaseDatabase.instance;
    final users = UserRepository(db);
    final chats = ChatRepository(db);
    final messages = MessageRepository(db);
    final transfers = TransferRepository(db);
    final settings = SettingsRepository(db);

    final docs = await getApplicationDocumentsDirectory();
    final store = MediaStore(Directory(p.join(docs.path, 'media')));
    await store.init();

    // 1. Crash recovery before anything can send.
    await messages.recoverAfterRestart();
    await transfers.recoverAfterRestart();

    // 2. Device identity (key never leaves the phone).
    final identity = IdentityService(SecureSecretStore());
    await identity.init(uid);

    final presence = PresenceService(rtdb, uid);
    final directory = DirectoryService(rtdb, uid, users, chats);
    final signaling = SignalingService(rtdb, uid, identity, users, directory);
    final push = PushService(rtdb, uid);

    late final RaabtaSession session;
    Future<bool> authorize(String chatId, String peer) async {
      if (await users.isBlocked(peer)) return false;
      final dmPeer = peerFromDmChatId(chatId, uid);
      if (dmPeer != null) {
        if (dmPeer != peer) return false;
        final u = await users.get(peer);
        await chats.ensureDm(me: uid, peer: peer, title: u?.name ?? 'Friend');
        return true;
      }
      if (isGroupChatId(chatId)) {
        return await chats.isMember(chatId, peer) && await chats.isMember(chatId, uid);
      }
      return false;
    }

    final engine = TransferEngine(
      me: uid,
      messages: messages,
      transfers: transfers,
      store: store,
      authorize: authorize,
    );
    Future<bool> allowRelay() => settings.getBool(SettingsRepository.allowRelay, fallback: true);
    final peers = PeerManager(me: uid, signaling: signaling, presence: presence, engine: engine, allowRelay: allowRelay);
    final outbox = Outbox(
      me: uid,
      chats: chats,
      messages: messages,
      store: store,
      engine: engine,
      requestConnection: (peer) => session.requestConnection(peer),
      isBlocked: users.isBlocked,
      onSent: (m) => unawaited(session.notifications.onSent(m)),
    );
    final calls = CallService(
      me: uid,
      signaling: signaling,
      presence: presence,
      allowRelay: allowRelay,
      onCallLog: (peer, text, {required bool outgoing, required bool missed}) =>
          session.logCall(peer, text, outgoing: outgoing, missed: missed),
      isBlocked: users.isBlocked,
    );

    final avatars = AvatarService(
      me: uid,
      dir: Directory(p.join(docs.path, 'media', 'avatars')),
      users: users,
      chats: chats,
      directory: directory,
      engine: engine,
    );
    await avatars.init();
    engine.onAttach = (peer) => unawaited(avatars.onPeerConnected(peer));
    engine.onCustom = (peer, env) async {
      try {
        if (await avatars.handle(peer, env)) return;
        await session._onControl(peer, env);
      } catch (e) {
        log('session', 'custom envelope error: $e');
      }
    };

    session = RaabtaSession._(
      uid: uid,
      db: db,
      users: users,
      chats: chats,
      messages: messages,
      transfers: transfers,
      settings: settings,
      store: store,
      identity: identity,
      presence: presence,
      directory: directory,
      signaling: signaling,
      push: push,
      engine: engine,
      peers: peers,
      outbox: outbox,
      calls: calls,
      avatars: avatars,
      contacts: ContactsSync(users),
      notifications: NotificationService(
        me: uid,
        users: users,
        chats: chats,
        settings: settings,
        engine: engine,
        calls: calls,
        openChatId: () => session.openChatId,
      ),
    );
    engine.isChatOpen = (chatId) => session.openChatId == chatId;

    // 3. Firebase listeners, then P2P. Publishing the key does not block
    //    start-up (it only matters to friends, and is retried next start).
    unawaited(directory.publishMyKey(identity.publicKeyB64).catchError((Object e) {
      log('session', 'publishMyKey: $e');
    }));
    directory.start();
    presence.start();
    signaling.start();
    peers.start();
    calls.start();
    unawaited(push.start());
    session.notifications.start();

    // Was the app opened by the user, or started silently by the
    // background service (after reboot / OS restart)?
    active = session;
    final life = WidgetsBinding.instance.lifecycleState;
    final visible = life == AppLifecycleState.resumed || (await NativeBridge.isUiVisible() ?? life == null);
    session._foreground = !visible; // force the first setForeground to apply
    await session.setForeground(visible);
    await session.applyKeepAlive();

    // 4. Housekeeping now and every 6 hours.
    unawaited(session._housekeeping());
    session._maintenance = Timer.periodic(const Duration(hours: 6), (_) => session._housekeeping());
    session._disappearTimer = Timer.periodic(const Duration(minutes: 1), (_) => session._expireMessages());
    unawaited(session._expireMessages());
    session._eventSub = engine.incoming.listen((e) => unawaited(session._onIncomingEvent(e.message)));
    return session;
  }

  /// Connect to [peer] if online; otherwise (rate-limited) ask the backend
  /// to push-notify them so they open the app.
  void requestConnection(String peer) {
    if (presence.isReachable(peer)) {
      peers.ensureConnected(peer);
      return;
    }
    final last = _wakeSentAt[peer] ?? 0;
    if (nowMs() - last > 60 * 1000) {
      _wakeSentAt[peer] = nowMs();
      signaling.sendWake(peer);
    }
  }

  /// "Receive when app is closed" (default on).
  Future<bool> keepAliveEnabled() => settings.getBool(NotificationService.keyKeepAlive, fallback: true);

  /// Starts/stops the Android background service and tells friends whether
  /// this phone can be reached while the app is closed.
  Future<void> applyKeepAlive() async {
    final on = await keepAliveEnabled();
    var running = false;
    if (on) {
      running = await NativeBridge.startKeepAlive();
    } else {
      await NativeBridge.stopKeepAlive();
    }
    peers.setKeepInBackground(running);
    await presence.setBackgroundReachable(running);
  }

  Future<void> setKeepAlive(bool on) async {
    await settings.setBool(NotificationService.keyKeepAlive, on);
    await applyKeepAlive();
  }

  /// App moved to foreground/background.
  Future<void> setForeground(bool fg) async {
    if (fg == _foreground) return;
    _foreground = fg;
    notifications.foreground = fg;
    await presence.setForeground(fg);
    peers.setForeground(fg);
    if (fg) {
      final pending = {...await messages.peersWithPending(), ...await messages.peersWithPendingOps()};
      for (final p in pending) {
        requestConnection(p);
      }
    }
  }

  Future<void> openChat(String chatId) async {
    openChatId = chatId;
    notifications.clearChat(chatId);
    await markRead(chatId);
  }

  void closeChat(String chatId) {
    if (openChatId == chatId) openChatId = null;
  }

  Future<void> markRead(String chatId) async {
    final receipts = await settings.getBool(SettingsRepository.readReceipts, fallback: true);
    final n = await messages.markChatRead(chatId, uid, sendReceipts: receipts);
    await chats.resetUnread(chatId);
    if (n > 0 && receipts) {
      for (final m in await chats.members(chatId)) {
        if (m != uid && engine.isOpen(m)) unawaited(engine.sendReadReceipts(m));
      }
    }
  }

  Future<void> logCall(String peer, String text, {required bool outgoing, required bool missed}) async {
    final u = await users.get(peer);
    final chatId = await chats.ensureDm(me: uid, peer: peer, title: u?.name ?? 'Friend');
    await messages.insertIncoming(
      Message(
        id: newId(),
        chatId: chatId,
        senderId: outgoing ? uid : peer,
        kind: MessageKind.system,
        body: text,
        createdAt: nowMs(),
        isOutgoing: false,
        status: missed ? 'received' : 'read',
      ),
      chatOpen: !missed || openChatId == chatId,
    );
  }

  /// Retention policy + orphan cleanup.
  Future<void> _housekeeping() async {
    try {
      final days = await settings.getInt(SettingsRepository.retentionDays, AppConfig.defaultRetentionDays);
      if (days > 0) {
        final cutoff = nowMs() - days * 24 * 3600 * 1000;
        for (final m in await messages.deliveredOutgoingMediaBefore(cutoff)) {
          await store.deleteIfExists(m.localPath);
          await messages.clearMediaPath(m.messageId);
        }
      }
      final open = (await transfers.listOpen()).map((t) => t.messageId).toSet();
      await store.cleanOrphanParts(open);
    } catch (e) {
      log('session', 'housekeeping: $e');
    }
  }

  /// "Delete for everyone" (only my own messages).
  Future<void> deleteForEveryone(Message m) async {
    if (!m.isOutgoing) return;
    final recipients = (await chats.members(m.chatId)).where((u) => u != uid).toList();
    await engine.deleteForEveryone(m.id, recipients);
    for (final r in recipients) {
      if (!engine.isOpen(r)) requestConnection(r);
    }
  }

  // ---------------------------------------------------------------------------
  // Chat actions (WhatsApp-style menu)

  Future<List<String>> _others(String chatId) async => (await chats.members(chatId)).where((u) => u != uid).toList();

  /// Emoji reaction on a message ('' removes mine).
  Future<void> react(Message m, String emoji) async {
    final current = m.reactions[uid];
    final e = current == emoji ? '' : emoji; // same emoji again = remove
    await messages.setReaction(m.id, uid, e);
    for (final peer in await _others(m.chatId)) {
      await engine.sendOrQueue(peer, 'react:${m.id}', T.react, {'id': m.id, 'e': e});
      if (!engine.isOpen(peer)) requestConnection(peer);
    }
  }

  /// Disappearing messages for everyone in the chat (0 = off).
  Future<void> setDisappearing(String chatId, int secs) async {
    await chats.setDisappear(chatId, secs);
    await messages.addSystem(chatId,
        secs == 0 ? 'You turned off disappearing messages' : 'You turned on disappearing messages (${formatTimer(secs)})');
    for (final peer in await _others(chatId)) {
      await engine.sendOrQueue(peer, 'disappear:$chatId', T.chatSet, {'chatId': chatId, 'disappear': secs});
      if (!engine.isOpen(peer)) requestConnection(peer);
    }
  }

  Future<void> _onControl(String peer, Map<String, dynamic> env) async {
    switch (env['t']) {
      case T.react:
        final id = env['id'];
        final e = env['e'];
        if (!isUuid(id) || e is! String || e.length > 16) return;
        final m = await messages.get(id as String);
        if (m == null || !await engine.authorize(m.chatId, peer)) return;
        await messages.setReaction(id, peer, e);
      case T.chatSet:
        final chatId = env['chatId'];
        final secs = env['disappear'];
        if (chatId is! String || secs is! int || secs < 0 || secs > 400 * 86400) return;
        if (!await engine.authorize(chatId, peer)) return;
        final current = await chats.get(chatId);
        if (current?.disappearSecs == secs) return;
        await chats.setDisappear(chatId, secs);
        final name = (await users.get(peer))?.displayName ?? 'Friend';
        await messages.addSystem(
            chatId,
            secs == 0
                ? '$name turned off disappearing messages'
                : '$name turned on disappearing messages (${formatTimer(secs)})');
    }
  }

  Future<void> _expireMessages() async {
    try {
      for (final c in await chats.withDisappearing()) {
        final paths = await messages.deleteOlderThan(c.id, nowMs() - c.disappearSecs * 1000);
        for (final p in paths) {
          await store.deleteIfExists(p);
        }
      }
    } catch (e) {
      log('session', 'disappearing: $e');
    }
  }

  /// Reminders for scheduled calls that friends send me.
  Future<void> _onIncomingEvent(Message m) async {
    if (m.eventType != 'schedule') return;
    final at = m.extra?['at'];
    if (at is! int || at <= nowMs()) return;
    final who = (await users.get(m.senderId))?.displayName ?? 'Friend';
    final title = (m.extra?['title'] as String?)?.trim();
    await NativeBridge.scheduleReminder(
      id: m.id,
      at: at,
      title: '📞 ${title == null || title.isEmpty ? 'Scheduled call' : title}',
      body: 'Call with $who is starting now. Tap to open the chat.',
      chatId: m.chatId,
    );
  }

  Future<void> sendCallLink(String chatId, {required bool video}) async {
    await outbox.sendText(
      chatId,
      '📞 Join my Raabta ${video ? 'video' : 'voice'} call — tap "Join call" to call me.',
      extra: {'type': 'calllink', 'host': uid, 'video': video},
    );
  }

  Future<void> scheduleCall(String chatId, {required String title, required int at, required bool video}) async {
    final t = title.trim().isEmpty ? 'Call' : title.trim();
    final m = await outbox.sendText(
      chatId,
      '📅 $t\n${formatWhen(at)} · ${video ? 'Video' : 'Voice'} call',
      extra: {'type': 'schedule', 'host': uid, 'at': at, 'title': t, 'video': video},
    );
    final chat = await chats.get(chatId);
    await NativeBridge.scheduleReminder(
      id: m.id,
      at: at,
      title: '📞 $t',
      body: 'Your scheduled call with ${chat?.title ?? 'your friends'} is starting now. Tap to open the chat.',
      chatId: chatId,
    );
  }

  Future<void> clearChat(String chatId, {bool keepStarred = false}) async {
    for (final p in await messages.clearChat(chatId, keepStarred: keepStarred)) {
      await store.deleteIfExists(p);
    }
  }

  Future<void> deleteChat(String chatId) async {
    await clearChat(chatId);
    await chats.setHidden(chatId, true);
    notifications.clearChat(chatId);
  }

  Future<void> setBlocked(String peer, bool blocked) async {
    await users.setBlocked(peer, blocked);
    final u = await users.get(peer);
    final chatId = await chats.ensureDm(me: uid, peer: peer, title: u?.name ?? 'Friend');
    await messages.addSystem(chatId, blocked ? 'You blocked this contact' : 'You unblocked this contact');
  }

  Future<void> report(String chatId, {required String reason, required bool includeMessages}) async {
    final chat = await chats.get(chatId);
    var sample = <String>[];
    if (includeMessages) {
      final list = await messages.listForChat(chatId, limit: 5);
      sample = [
        for (final m in list)
          if (!m.deleted && m.kind != MessageKind.system)
            '${m.isOutgoing ? 'Me' : ((await users.get(m.senderId))?.displayName ?? 'Friend')}: ${m.body ?? '[${m.kind.name}]'}',
      ];
    }
    await directory.report(
      chatTitle: chat?.title ?? 'Chat',
      targetUid: chat?.peerId,
      reason: reason,
      sample: sample,
    );
  }

  /// Writes the chat as text to Downloads/Raabta. Returns where it went.
  Future<String?> exportChat(String chatId) async {
    final chat = await chats.get(chatId);
    final title = chat?.title ?? 'Chat';
    final names = <String, String>{};
    Future<String> nameOf(String id) async =>
        names[id] ??= id == uid ? 'You' : ((await users.get(id))?.displayName ?? 'Friend');
    final buf = StringBuffer('Raabta chat with $title\nExported ${formatDateTime(nowMs())}\n\n');
    for (final m in await messages.allForChat(chatId)) {
      if (m.kind == MessageKind.system) {
        buf.writeln('[${formatDateTime(m.createdAt)}] ${m.body ?? ''}');
        continue;
      }
      final who = await nameOf(m.isOutgoing ? uid : m.senderId);
      String text;
      if (m.deleted) {
        text = 'This message was deleted';
      } else if (m.media != null) {
        text = '<${m.kind.name}: ${m.media!.fileName}>${m.body?.isNotEmpty == true ? ' ${m.body}' : ''}';
      } else {
        text = m.body ?? '';
      }
      buf.writeln('[${formatDateTime(m.createdAt)}] $who: $text');
    }
    final safe = title.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
    final name = 'Raabta chat with ${safe.isEmpty ? 'friend' : safe}.txt';
    final tmp = File(p.join((await getTemporaryDirectory()).path, name));
    await tmp.writeAsString(buf.toString(), flush: true);
    final saved = await NativeBridge.saveToDownloads(tmp.path, name);
    return saved;
  }

  Future<void> leaveGroup(String chatId) async {
    await directory.leaveGroup(groupIdFromChatId(chatId));
    await chats.removeMemberLocal(chatId, uid);
  }

  Future<void> dispose() async {
    if (identical(active, this)) active = null;
    _maintenance?.cancel();
    _disappearTimer?.cancel();
    await _eventSub?.cancel();
    await notifications.dispose();
    await avatars.dispose();
    calls.dispose();
    await peers.dispose();
    await engine.dispose();
    await signaling.stop();
    await directory.stop();
    await presence.stop();
    await push.stop();
  }
}
