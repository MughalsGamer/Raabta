import 'dart:async';

import 'package:firebase_database/firebase_database.dart';

class PeerPresence {
  const PeerPresence({required this.online, required this.lastChanged, this.reachable = false});

  /// App on screen right now ("online" in the UI).
  final bool online;
  final int lastChanged;

  /// App closed but its background connection is running, so P2P messages
  /// and calls can still reach it.
  final bool reachable;

  bool get available => online || reachable;
  static const offline = PeerPresence(online: false, lastChanged: 0);
}

/// Online/offline presence using RTDB's .info/connected + onDisconnect.
/// "Online" means: app is in the foreground and connected to Firebase.
class PresenceService {
  PresenceService(this._db, this._uid);

  final FirebaseDatabase _db;
  final String _uid;

  StreamSubscription<DatabaseEvent>? _connSub;
  StreamSubscription<DatabaseEvent>? _allSub;
  bool _foreground = true;
  bool _background = false;
  bool _connected = false;

  final _presence = <String, PeerPresence>{};
  final _controller = StreamController<Map<String, PeerPresence>>.broadcast();

  Stream<Map<String, PeerPresence>> get stream => _controller.stream;
  Map<String, PeerPresence> get current => Map.unmodifiable(_presence);
  bool isOnline(String uid) => _presence[uid]?.online ?? false;

  /// Online or reachable in the background.
  bool isReachable(String uid) => _presence[uid]?.available ?? false;

  DatabaseReference get _me => _db.ref('status/$_uid');

  void start() {
    _connSub = _db.ref('.info/connected').onValue.listen((e) async {
      _connected = e.snapshot.value == true;
      if (!_connected) return;
      await _me.onDisconnect().set({'state': 'offline', 'lastChanged': ServerValue.timestamp});
      await _publish();
    });
    _allSub = _db.ref('status').onValue.listen((e) {
      _presence.clear();
      final v = e.snapshot.value;
      if (v is Map) {
        v.forEach((k, s) {
          if (s is Map) {
            _presence[k.toString()] = PeerPresence(
              online: s['state'] == 'online',
              lastChanged: (s['lastChanged'] as num?)?.toInt() ?? 0,
              reachable: s['reachable'] == true,
            );
          }
        });
      }
      _controller.add(current);
    }, onError: (_) {});
  }

  Future<void> setForeground(bool fg) async {
    _foreground = fg;
    if (_connected) await _publish();
  }

  /// Background connection (keep-alive service) on/off.
  Future<void> setBackgroundReachable(bool on) async {
    _background = on;
    if (_connected) await _publish();
  }

  Future<void> _publish() async {
    try {
      await _me.set({
        'state': _foreground ? 'online' : 'offline',
        'lastChanged': ServerValue.timestamp,
        'reachable': _foreground || _background,
      });
    } catch (_) {}
  }

  Future<void> stop() async {
    await _connSub?.cancel();
    await _allSub?.cancel();
    try {
      await _me.set({'state': 'offline', 'lastChanged': ServerValue.timestamp});
      await _me.onDisconnect().cancel();
    } catch (_) {}
    await _controller.close();
  }
}
