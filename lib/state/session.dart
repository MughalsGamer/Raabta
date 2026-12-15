import 'dart:async';
import 'dart:io';

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/config.dart';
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
    );
    final calls = CallService(
      me: uid,
      signaling: signaling,
      presence: presence,
      allowRelay: allowRelay,
      onCallLog: (peer, text, {required bool outgoing, required bool missed}) =>
          session.logCall(peer, text, outgoing: outgoing, missed: missed),
    );

    final avatars = AvatarService(
      me: uid,
      dir: Directory(p.join(docs.path, 'media', 'avatars')),
      users: users,
      directory: directory,
      engine: engine,
    );
    await avatars.init();
    engine.onAttach = (peer) => unawaited(avatars.onPeerConnected(peer));
    engine.onCustom = (peer, env) async {
      try {
        await avatars.handle(peer, env);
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

  Future<void> leaveGroup(String chatId) async {
    await directory.leaveGroup(groupIdFromChatId(chatId));
    await chats.removeMemberLocal(chatId, uid);
  }

  Future<void> dispose() async {
    if (identical(active, this)) active = null;
    _maintenance?.cancel();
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
