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

/// Tone choice as shown in Settings.
class ToneInfo {
  const ToneInfo({required this.message, required this.call});
  final String message;
  final String call;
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

  // ---- notifications
  static Future<void> showMessage({required int id, required String title, required String body, required String chatId}) =>
      _invoke('showMessage', {'id': id, 'title': title, 'body': body, 'chatId': chatId});

  static Future<void> cancel(int id) => _invoke('cancel', {'id': id});

  static Future<void> showIncomingCall({required String callId, required String name, required bool video}) =>
      _invoke('showIncomingCall', {'callId': callId, 'name': name, 'video': video});

  static Future<void> cancelCall() => _invoke('cancelCall');

  // ---- sounds
  static Future<void> playRingtone() => _invoke('playRingtone');
  static Future<void> stopRingtone() => _invoke('stopRingtone');
  static Future<void> playMessageTone() => _invoke('playMessageTone');

  static Future<ToneInfo> getTones() async {
    final m = await _invoke<Map>('getTones');
    return ToneInfo(
      message: (m?['message'] as String?) ?? 'Default',
      call: (m?['call'] as String?) ?? 'Default',
    );
  }

  /// type: 'message' | 'call'. uri: a content:// uri, 'silent', or null for the phone default.
  static Future<String?> setTone(String type, String? uri) => _invoke<String>('setTone', {'type': type, 'uri': uri});

  /// Copies an audio file into the phone's Ringtones/Notifications and selects it.
  /// Needs Android 10+. Returns the new tone title, or null on failure.
  static Future<String?> importTone(String type, String path) =>
      _invoke<String>('importTone', {'type': type, 'path': path});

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

  static Future<bool> isBatteryExempt() async => await _invoke<bool>('isBatteryExempt') ?? true;
  static Future<bool> canFullScreen() async => await _invoke<bool>('canFullScreen') ?? true;
  static Future<void> openFullScreenSettings() => _invoke('openFullScreenSettings');

  /// Is the app's screen visible right now? null when unknown (no native code).
  static Future<bool?> isUiVisible() => _invoke<bool>('isUiVisible');

  /// A notification tap that happened before Flutter was listening.
  static Future<LaunchAction?> takeLaunchAction() async => LaunchAction.fromMap(await _invoke<Map>('takeLaunchAction'));
}
