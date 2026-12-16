import 'dart:async';

import '../../core/log.dart';
import '../../data/models/models.dart';
import '../../data/repositories/chat_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/user_repository.dart';
import '../platform/native_bridge.dart';
import '../rtc/call_service.dart';
import '../transfer/transfer_engine.dart';

/// Turns incoming messages and calls into sounds and Android notifications.
///
///  * App on screen, chat open  → nothing (the chat shows it).
///  * App on screen, other chat → message tone (HomeShell shows a banner).
///  * App closed / in background → notification with the chosen tone.
///  * Incoming call: ringtone on screen, full-screen call notification off screen.
class NotificationService {
  NotificationService({
    required this.me,
    required this.users,
    required this.chats,
    required this.settings,
    required this.engine,
    required this.calls,
    required this.openChatId,
  });

  final String me;
  final UserRepository users;
  final ChatRepository chats;
  final SettingsRepository settings;
  final TransferEngine engine;
  final CallService calls;
  final String? Function() openChatId;

  static const keyEnabled = 'notify_enabled';
  static const keyPreview = 'notify_preview';
  static const keyInAppSound = 'notify_inapp_sound';
  static const keyKeepAlive = 'keep_alive';

  bool _foreground = true;
  StreamSubscription? _sub;
  StreamSubscription? _actionSub;
  CallPhase _lastPhase = CallPhase.idle;
  bool _callShown = false;

  /// Recent lines per chat for the notification body.
  final Map<String, List<String>> _lines = {};

  static int notifIdFor(String chatId) => chatId.hashCode & 0x3fffffff;

  void start() {
    _sub = engine.incoming.listen((e) => unawaited(_onMessage(e.message)));
    calls.addListener(_onCall);
    _actionSub = NativeBridge.callActions.listen((a) {
      if (a.action == 'decline_call' && calls.phase == CallPhase.incoming && (a.callId == null || a.callId == calls.callId)) {
        unawaited(calls.reject());
      }
    });
  }

  set foreground(bool fg) {
    final changed = fg != _foreground;
    _foreground = fg;
    if (!changed) return;
    // Switch an incoming call between "ringing screen" and "notification".
    if (calls.phase == CallPhase.incoming) {
      if (fg) {
        unawaited(NativeBridge.cancelCall().then((_) => NativeBridge.playRingtone(video: calls.video)));
        _callShown = false;
      } else {
        unawaited(_showCallNotification());
      }
    }
    if (fg && openChatId() != null) clearChat(openChatId()!);
  }

  /// Chat opened: remove its notification.
  void clearChat(String chatId) {
    _lines.remove(chatId);
    unawaited(NativeBridge.cancel(notifIdFor(chatId)));
  }

  Future<void> _onMessage(Message m) async {
    try {
      if (m.isOutgoing || m.senderId == me || m.kind == MessageKind.system) return;
      if (!await settings.getBool(keyEnabled, fallback: true)) return;
      final chat = await chats.get(m.chatId);
      if (chat == null || chat.isMuted) return;
      final isGroup = chat.isGroup;
      if (_foreground) {
        if (!await settings.getBool(keyInAppSound, fallback: true)) return;
        if (openChatId() == m.chatId) {
          await NativeBridge.playMessageTone(type: ToneType.inchat);
          return;
        }
        await NativeBridge.playMessageTone(type: isGroup ? ToneType.group : ToneType.message, uri: chat.toneUri);
        return;
      }
      final sender = (await users.get(m.senderId))?.displayName ?? 'Friend';
      final showText = await settings.getBool(keyPreview, fallback: true);
      final text = showText ? _preview(m) : 'New message';
      final lines = _lines.putIfAbsent(m.chatId, () => []);
      lines.add(isGroup ? '$sender: $text' : text);
      if (lines.length > 6) lines.removeAt(0);
      final title = isGroup ? chat.title : sender;
      final body = lines.length == 1 ? lines.first : '${lines.join('\n')}\n(${lines.length} new messages)';
      await NativeBridge.showMessage(
        id: notifIdFor(m.chatId),
        title: title,
        body: body,
        chatId: m.chatId,
        group: isGroup,
        tone: chat.toneUri,
      );
    } catch (e) {
      log('notify', 'message notification failed: $e');
    }
  }

  String _preview(Message m) => switch (m.kind) {
        MessageKind.text => switch (m.eventType) {
            'calllink' => '📞 Call link',
            'schedule' => '📅 Scheduled a call',
            _ => m.body ?? '',
          },
        MessageKind.image => '📷 Photo',
        MessageKind.video => '🎥 Video',
        MessageKind.voice => '🎤 Voice message',
        MessageKind.audio => '🎵 Audio',
        MessageKind.document => '📄 Document',
        MessageKind.system => m.body ?? '',
      };

  void _onCall() {
    final phase = calls.phase;
    if (phase == _lastPhase) return;
    final was = _lastPhase;
    _lastPhase = phase;
    if (phase == CallPhase.outgoing) {
      unawaited(NativeBridge.playOutgoing());
    } else if (was == CallPhase.outgoing) {
      unawaited(NativeBridge.stopOutgoing());
    }
    if (phase == CallPhase.incoming) {
      if (_foreground) {
        unawaited(NativeBridge.playRingtone(video: calls.video));
      } else {
        unawaited(_showCallNotification());
      }
    } else if (was == CallPhase.incoming) {
      unawaited(NativeBridge.stopRingtone());
      if (_callShown) {
        _callShown = false;
        unawaited(NativeBridge.cancelCall());
      }
    }
  }

  Future<void> _showCallNotification() async {
    final peer = calls.peerId;
    final id = calls.callId;
    if (peer == null || id == null) return;
    final name = (await users.get(peer))?.displayName ?? 'Friend';
    if (calls.phase != CallPhase.incoming || calls.callId != id) return;
    _callShown = true;
    await NativeBridge.showIncomingCall(callId: id, name: name, video: calls.video);
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    await _actionSub?.cancel();
    calls.removeListener(_onCall);
    await NativeBridge.stopRingtone();
    await NativeBridge.stopOutgoing();
    await NativeBridge.cancelCall();
  }

  /// "Message sent" sound (in-app sounds on, chat not muted).
  Future<void> onSent(Message m) async {
    if (!_foreground) return;
    if (!await settings.getBool(keyInAppSound, fallback: true)) return;
    final chat = await chats.get(m.chatId);
    if (chat?.isMuted == true) return;
    await NativeBridge.playMessageTone(type: ToneType.sent);
  }
}
