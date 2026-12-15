import 'dart:async';

import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

/// FCM: registers this device's token and surfaces foreground pushes.
///
/// Pushes are sent by the optional Cloud Function (firebase/functions) when
/// a friend writes /wake/{uid}. They carry NO message content — they only
/// tell the user to open the app so the phones can connect directly.
class PushService {
  PushService(this._db, this._uid);

  final FirebaseDatabase _db;
  final String _uid;
  final _foreground = StreamController<RemoteMessage>.broadcast();
  final List<StreamSubscription> _subs = [];

  Stream<RemoteMessage> get foregroundMessages => _foreground.stream;

  Future<void> start() async {
    final fm = FirebaseMessaging.instance;
    try {
      await fm.requestPermission(alert: true, badge: true, sound: true);
      final token = await fm.getToken();
      if (token != null) await _db.ref('tokens/$_uid').set(token);
      _subs.add(fm.onTokenRefresh.listen((t) => _db.ref('tokens/$_uid').set(t)));
    } catch (_) {
      // No Google Play services / permission denied: app still works while open.
    }
    _subs.add(FirebaseMessaging.onMessage.listen(_foreground.add));
  }

  Future<void> stop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    try {
      await _db.ref('tokens/$_uid').remove();
    } catch (_) {}
    await _foreground.close();
  }
}
