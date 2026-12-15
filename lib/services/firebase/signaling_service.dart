import 'dart:async';
import 'dart:convert';

import 'package:firebase_database/firebase_database.dart';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../data/repositories/user_repository.dart';
import '../security/identity_service.dart';
import '../security/signal_auth.dart';
import 'directory_service.dart';

/// A verified signaling message.
class Signal {
  Signal({required this.from, required this.type, required this.body, required this.ts});
  final String from;
  final String type;
  final Map<String, dynamic> body;
  final int ts;
}

/// WebRTC signaling over RTDB: /signals/{toUid}/{pushId}.
///
/// Every signal is Ed25519-signed by the sender's device key and verified
/// against the key we pinned for that friend. Unsigned, re-targeted, stale
/// or replayed signals are dropped. Firebase sees *that* two friends are
/// connecting (and SDP/ICE, which include IP addresses) but cannot forge or
/// tamper with a connection without the signature failing.
class SignalingService {
  SignalingService(this._db, this._uid, this._identity, this._users, this._directory);

  final FirebaseDatabase _db;
  final String _uid;
  final IdentityService _identity;
  final UserRepository _users;
  final DirectoryService _directory;
  final _guard = ReplayGuard();

  final _incoming = StreamController<Signal>.broadcast();
  final _keyWarnings = StreamController<String>.broadcast();
  StreamSubscription<DatabaseEvent>? _sub;

  Stream<Signal> get incoming => _incoming.stream;

  /// Emits a friend's uid when their advertised key no longer matches.
  Stream<String> get keyWarnings => _keyWarnings.stream;

  void start() {
    _sub = _db.ref('signals/$_uid').onChildAdded.listen((e) async {
      final snap = e.snapshot;
      // Consume immediately: inbox is a queue, not storage.
      unawaited(snap.ref.remove().catchError((_) {}));
      final v = snap.value;
      if (v is! Map) return;
      await _handle(Map<String, dynamic>.from(v));
    }, onError: (Object e) => log('signal', 'listen error $e'));
  }

  Future<void> _handle(Map<String, dynamic> m) async {
    final from = m['from'];
    final type = m['type'];
    final body = m['body'];
    final ts = (m['ts'] as num?)?.toInt();
    final nonce = m['nonce'];
    final sig = m['sig'];
    if (from is! String || type is! String || body is! String || ts == null || nonce is! String || sig is! String) {
      return;
    }
    if (body.length > 64 * 1024) return;

    var user = await _users.get(from);
    if (user == null || user.signPub == null) {
      // First contact: pin the advertised key (TOFU).
      final pub = await _directory.fetchSignPub(from);
      if (pub == null) return;
      await _users.upsertMember(id: from, name: user?.name ?? 'Friend', advertisedSignPub: pub);
      user = await _users.get(from);
    }
    if (user == null || user.signPub == null) return;
    if (user.keyChanged) {
      _keyWarnings.add(from);
      log('signal', 'key changed for $from — refusing until user accepts');
      return;
    }
    final canonical = canonicalSignal(from: from, to: _uid, type: type, ts: ts, nonce: nonce, body: body);
    if (!await IdentityService.verify(canonical, sig, user.signPub!)) {
      log('signal', 'bad signature from $from');
      return;
    }
    if (!_guard.accept(nonce, ts)) return;

    Map<String, dynamic> decoded;
    try {
      decoded = Map<String, dynamic>.from(jsonDecode(body) as Map);
    } catch (_) {
      return;
    }
    _incoming.add(Signal(from: from, type: type, body: decoded, ts: ts));
  }

  Future<void> send(String to, String type, Map<String, dynamic> body) async {
    final ts = nowMs();
    final nonce = newId();
    final bodyStr = jsonEncode(body);
    final sig = await _identity.sign(canonicalSignal(from: _uid, to: to, type: type, ts: ts, nonce: nonce, body: bodyStr));
    await _db.ref('signals/$to').push().set({
      'from': _uid,
      'type': type,
      'body': bodyStr,
      'ts': ts,
      'nonce': nonce,
      'sig': sig,
    });
  }

  /// Asks the backend (Cloud Function, optional) to push-notify an offline
  /// friend. Contains no message content.
  Future<void> sendWake(String to, {String kind = 'message'}) async {
    try {
      await _db.ref('wake/$to').push().set({'from': _uid, 'kind': kind, 'ts': ServerValue.timestamp});
    } catch (_) {}
  }

  Future<void> stop() async {
    await _sub?.cancel();
    await _incoming.close();
    await _keyWarnings.close();
  }
}
