import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/log.dart';

/// Something the user tapped outside the app (a notification or its buttons).
class LaunchAction {
  const LaunchAction(this.action, {this.chatId, this.callId});

  /// open_chat | show_call | answer_call | decline_call
  final String action;
  final String? chatId;
  final String? callId;

  static LaunchAction? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final a = raw['action'];
    if (a is! String) return null;
    return LaunchAction(a, chatId: raw['chatId'] as String?, callId: raw['callId'] as String?);
  }

  @override
  String toString() => 'LaunchAction($action, chat=$chatId, call=$callId)';
}

/// Tone types: message received, group message, message sent,
/// incoming call, outgoing call (ringback).
class ToneType {
  static const message = 'message'; // notification, app closed / other chat
  static const group = 'group';
  static const inchat = 'inchat'; // message arrives in the chat that is open
  static const sent = 'sent';
  static const call = 'call';
  static const video = 'video';
  static const outgoing = 'outgoing';
  static const reminder = 'reminder';
  static const all = [message, group, inchat, sent, call, video, outgoing, reminder];

  static String label(String t) => switch (t) {
        message => 'Message notification',
        group => 'Group message',
        inchat => 'Message received in open chat',
        sent => 'Message sent',
        call => 'Incoming voice call',
        video => 'Incoming video call',
        outgoing => 'Outgoing call (ringback)',
        reminder => 'Scheduled call reminder',
        _ => t,
      };

  static bool isRing(String t) => t == call || t == video || t == outgoing;
}

/// A tone saved on the phone.
class PhoneTone {
  const PhoneTone(this.title, this.uri);
  final String title;
  final String uri;
}

/// Thin wrapper over the Android code written by tool/setup_android.dart
/// (RaabtaNative.kt / MainActivity.kt). Every call is safe on platforms
/// without that code (tests, web): it just does nothing.
class NativeBridge {
  NativeBridge._();

  static const _ch = MethodChannel('raabta/native');
  static const _ui = MethodChannel('raabta/native-ui');

  static final _actions = StreamController<LaunchAction>.broadcast();
  static final _callActions = StreamController<LaunchAction>.broadcast();
  static bool _initialised = false;

  /// Notification taps (open_chat / show_call / answer_call). HomeShell listens.
  static Stream<LaunchAction> get actions => _actions.stream;

  /// "Decline" pressed on the call notification. NotificationService listens.
  static Stream<LaunchAction> get callActions => _callActions.stream;

  static void init() {
    if (_initialised) return;
    _initialised = true;
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'launchAction':
          final a = LaunchAction.fromMap(call.arguments);
          if (a == null) return false;
          if (!_actions.hasListener) return false; // stays pending natively
          _actions.add(a);
          return true;
        case 'callAction':
          final args = call.arguments;
          if (args is Map && args['action'] == 'decline') {
            _callActions.add(LaunchAction('decline_call', callId: args['callId'] as String?));
          }
          return true;
      }
      return null;
    });
  }

  static Future<T?> _invoke<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } catch (e) {
      log('native', '$method failed: $e');
      return null;
    }
  }

  /// Version of the Android code (null = tool/setup_android.dart not run).
  static const expectedNativeVersion = 9;
  static Future<int?> nativeVersion() => _invoke<int>('ping');

  // ---- notifications
  static Future<void> showMessage({
    required int id,
    required String title,
    required String body,
    required String chatId,
    bool group = false,
    String? tone,
  }) =>
      _invoke('showMessage', {'id': id, 'title': title, 'body': body, 'chatId': chatId, 'group': group, 'tone': tone});

  static Future<void> cancel(int id) => _invoke('cancel', {'id': id});

  static Future<void> showIncomingCall({required String callId, required String name, required bool video}) =>
      _invoke('showIncomingCall', {'callId': callId, 'name': name, 'video': video});

  static Future<void> cancelCall() => _invoke('cancelCall');

  // ---- sounds
  static Future<void> playRingtone({bool video = false}) => _invoke('playRingtone', {'video': video});
  static Future<void> stopRingtone() => _invoke('stopRingtone');
  /// Plays a tone once: [type] message / group / sent, or a chat's own [uri].
  static Future<void> playMessageTone({String type = ToneType.message, String? uri}) =>
      _invoke('playMessageTone', {'type': type, 'uri': uri});

  static Future<void> playOutgoing() => _invoke('playOutgoing');
  static Future<void> stopOutgoing() => _invoke('stopOutgoing');

  /// Current tone title for every [ToneType].
  static Future<Map<String, String>> getTones() async {
    final m = await _invoke<Map>('getTones');
    return {for (final t in ToneType.all) t: (m?[t] as String?) ?? 'Default'};
  }

  /// Stored choice per [ToneType]: null = default, 'silent', or a uri.
  static Future<Map<String, String?>> getToneUris() async {
    final m = await _invoke<Map>('getToneUris');
    return {for (final t in ToneType.all) t: m?[t] as String?};
  }

  /// uri: a content:// uri, 'silent', or null for the default.
  static Future<String?> setTone(String type, String? uri) => _invoke<String>('setTone', {'type': type, 'uri': uri});

  /// Tones saved on the phone. kind: notification | ringtone | alarm.
  static Future<List<PhoneTone>> listTones(String kind) async {
    final l = await _invoke<List>('listTones', {'kind': kind});
    return [
      for (final e in l ?? const [])
        if (e is Map && e['uri'] is String) PhoneTone((e['title'] as String?) ?? 'Tone', e['uri'] as String),
    ];
  }

  static Future<String> toneTitleFor(String? uri) async => await _invoke<String>('toneTitleFor', {'uri': uri}) ?? 'Custom';

  static Future<void> previewTone(String? uri, {String type = ToneType.message}) =>
      _invoke('previewTone', {'uri': uri, 'type': type});
  static Future<void> stopPreview() => _invoke('stopPreview');

  /// Copies an audio file into the phone's tones (Android 10+).
  /// Returns the new tone, or null on failure.
  static Future<PhoneTone?> importTone(String type, String path) async {
    final m = await _invoke<Map>('importTone', {'type': type, 'path': path});
    final uri = m?['uri'];
    if (uri is! String) return null;
    return PhoneTone((m?['title'] as String?) ?? 'Custom', uri);
  }

  // ---- reminders, files, sharing
  static Future<bool> scheduleReminder({
    required String id,
    required int at,
    required String title,
    required String body,
    required String chatId,
  }) async =>
      await _invoke<bool>('scheduleReminder', {'id': id, 'at': at, 'title': title, 'body': body, 'chatId': chatId}) ??
      false;

  static Future<void> cancelReminder(String id) => _invoke('cancelReminder', {'id': id});

  /// Copies [path] to Downloads/Raabta. Returns the place, or null.
  static Future<String?> saveToDownloads(String path, String name, {String mime = 'text/plain'}) =>
      _invoke<String>('saveToDownloads', {'path': path, 'name': name, 'mime': mime});

  static Future<bool> shareText(String text, {String? subject, String title = 'Share'}) async =>
      await _invoke<bool>('shareText', {'text': text, 'subject': subject, 'title': title}) ?? false;

  /// Opens Android's own tone picker. Returns the picked uri ('silent' for
  /// Silent) or null if the user backed out.
  static Future<String?> pickSystemTone(String type) async {
    try {
      final r = await _ui.invokeMethod<Map>('pickTone', {'type': type});
      return r?['uri'] as String?;
    } on MissingPluginException {
      return null;
    } catch (e) {
      log('native', 'pickTone failed: $e');
      return null;
    }
  }

  // ---- background connection
  static Future<bool> startKeepAlive() async => await _invoke<bool>('startKeepAlive') ?? false;
  static Future<void> stopKeepAlive() => _invoke('stopKeepAlive');

  /// Opens the phone maker's auto-start page (OPPO, Xiaomi, Vivo…).
  /// Returns false if only the normal app-info page could be opened.
  static Future<bool> openAutostartSettings() async => await _invoke<bool>('openAutostartSettings') ?? false;

  /// Android's own "allow to always run in background?" dialog.
  static Future<void> requestBatteryExemption() => _invoke('requestBatteryExemption');
  static Future<bool> canExactAlarms() async => await _invoke<bool>('canExactAlarms') ?? true;
  static Future<String> manufacturer() async => await _invoke<String>('manufacturer') ?? '';

  static Future<bool> isBatteryExempt() async => await _invoke<bool>('isBatteryExempt') ?? true;
  static Future<bool> canFullScreen() async => await _invoke<bool>('canFullScreen') ?? true;
  static Future<void> openFullScreenSettings() => _invoke('openFullScreenSettings');

  /// Is the app's screen visible right now? null when unknown (no native code).
  static Future<bool?> isUiVisible() => _invoke<bool>('isUiVisible');

  /// A notification tap that happened before Flutter was listening.
  static Future<LaunchAction?> takeLaunchAction() async => LaunchAction.fromMap(await _invoke<Map>('takeLaunchAction'));
}
