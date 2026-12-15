import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/config.dart';
import '../../core/ids.dart';
import '../../core/log.dart';
import '../firebase/presence_service.dart';
import '../firebase/signaling_service.dart';
import '../transfer/protocol.dart';
import '../transfer/transfer_engine.dart';

enum LinkState { offline, connecting, connected }

/// One WebRTC peer connection with one reliable, ordered DataChannel.
class PeerLink implements DataPipe {
  PeerLink(this.peerId, this.sessionId, this.pc);

  @override
  final String peerId;
  final String sessionId;
  final RTCPeerConnection pc;
  RTCDataChannel? dc;

  bool _open = false;
  bool closed = false;
  bool remoteDescSet = false;
  final List<RTCIceCandidate> pendingIce = [];
  int _maxMessageSize = 65536;
  Timer? connectTimeout;
  Timer? disconnectGrace;

  @override
  bool get isOpen => _open && !closed;

  bool get connecting => !_open && !closed;

  @override
  int get maxMessageSize => _maxMessageSize;

  void readRemoteSdp(String? sdp) {
    final m = RegExp(r'a=max-message-size:(\d+)').firstMatch(sdp ?? '');
    final v = m == null ? null : int.tryParse(m.group(1)!);
    // 0 means "no limit" in the spec; libwebrtc accepts 256 KiB.
    _maxMessageSize = (v == null) ? 65536 : (v == 0 ? 262144 : v);
  }

  @override
  void sendText(String text) {
    if (isOpen) unawaited(dc!.send(RTCDataChannelMessage(text)).catchError((_) {}));
  }

  @override
  void sendBinary(Uint8List bytes) {
    if (isOpen) unawaited(dc!.send(RTCDataChannelMessage.fromBinary(bytes)).catchError((_) {}));
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    _open = false;
    connectTimeout?.cancel();
    disconnectGrace?.cancel();
    try {
      await dc?.close();
    } catch (_) {}
    try {
      await pc.close();
    } catch (_) {}
  }
}

/// Keeps a direct P2P link to every online friend while the app is in the
/// foreground. The friend with the smaller uid always creates the offer,
/// which avoids "glare"; the other side asks for one with `p2p-hello`.
class PeerManager {
  PeerManager({
    required this.me,
    required this.signaling,
    required this.presence,
    required this.engine,
    required this.allowRelay,
  });

  final String me;
  final SignalingService signaling;
  final PresenceService presence;
  final TransferEngine engine;
  final Future<bool> Function() allowRelay;

  final Map<String, PeerLink> _links = {};
  final Map<String, int> _failures = {};
  final Map<String, Timer> _retry = {};
  final Map<String, List<Map<String, dynamic>>> _earlyIce = {};
  final Map<String, int> _helloAt = {};
  final _states = StreamController<Map<String, LinkState>>.broadcast();
  final List<StreamSubscription> _subs = [];
  bool _foreground = true;

  /// Keep P2P links while the app is closed (keep-alive service running).
  bool _keepInBackground = false;
  bool get _active => _foreground || _keepInBackground;

  Stream<Map<String, LinkState>> get states => _states.stream;

  Map<String, LinkState> get current => {
        for (final e in _links.entries) e.key: e.value.isOpen ? LinkState.connected : LinkState.connecting,
      };

  LinkState stateOf(String peer) {
    final l = _links[peer];
    if (l == null) return LinkState.offline;
    return l.isOpen ? LinkState.connected : LinkState.connecting;
  }

  void _emit() {
    if (!_states.isClosed) _states.add(current);
  }

  void start() {
    _subs.add(signaling.incoming.listen(_onSignal));
    _subs.add(presence.stream.listen((map) {
      if (!_active) return;
      map.forEach((uid, p) {
        if (uid != me && p.available) ensureConnected(uid);
      });
    }));
    _subs.add(Connectivity().onConnectivityChanged.listen((_) {
      // Network changed (Wi-Fi <-> mobile data): reconnect quickly.
      _failures.clear();
      Future<void>.delayed(const Duration(milliseconds: 800), connectAllOnline);
    }));
  }

  void setForeground(bool fg) {
    _foreground = fg;
    if (fg) connectAllOnline();
  }

  void setKeepInBackground(bool on) {
    _keepInBackground = on;
    if (on) connectAllOnline();
  }

  void connectAllOnline() {
    if (!_active) return;
    presence.current.forEach((uid, p) {
      if (uid != me && p.available) ensureConnected(uid);
    });
  }

  Future<void> ensureConnected(String peer) async {
    if (peer == me) return;
    final l = _links[peer];
    if (l != null && (l.isOpen || l.connecting)) return;
    try {
      if (me.compareTo(peer) < 0) {
        await _startOffer(peer);
      } else {
        final last = _helloAt[peer] ?? 0;
        if (nowMs() - last < 10000) return;
        _helloAt[peer] = nowMs();
        await signaling.send(peer, 'p2p-hello', {});
      }
    } catch (e) {
      log('peer', 'ensureConnected failed: $e');
      _scheduleRetry(peer);
    }
  }

  Future<PeerLink> _createLink(String peer, String sid) async {
    final old = _links.remove(peer);
    if (old != null) {
      await old.close();
      await engine.detach(peer);
    }
    final relay = await allowRelay();
    final pc = await createPeerConnection(AppConfig.iceConfiguration(allowRelay: relay));
    final link = PeerLink(peer, sid, pc);
    _links[peer] = link;
    _emit();

    pc.onIceCandidate = (RTCIceCandidate c) {
      if (c.candidate == null || link.closed) return;
      unawaited(signaling.send(peer, 'p2p-ice', {
        'sid': sid,
        'c': c.candidate,
        'm': c.sdpMid,
        'i': c.sdpMLineIndex,
      }).catchError((_) {}));
    };
    pc.onConnectionState = (RTCPeerConnectionState s) {
      switch (s) {
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          _down(link);
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          link.disconnectGrace?.cancel();
          link.disconnectGrace = Timer(const Duration(seconds: 6), () => _down(link));
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          link.disconnectGrace?.cancel();
        default:
          break;
      }
    };

    final init = RTCDataChannelInit()
      ..negotiated = true
      ..id = 0
      ..ordered = true;
    final dc = await pc.createDataChannel('raabta', init);
    link.dc = dc;
    dc.onDataChannelState = (RTCDataChannelState st) {
      if (st == RTCDataChannelState.RTCDataChannelOpen && !link.closed) {
        link._open = true;
        link.connectTimeout?.cancel();
        _failures[peer] = 0;
        log('peer', 'connected to $peer');
        engine.attach(link);
        _emit();
      } else if (st == RTCDataChannelState.RTCDataChannelClosed) {
        _down(link);
      }
    };
    dc.onMessage = (RTCDataChannelMessage msg) {
      if (link.closed) return;
      if (msg.isBinary) {
        engine.onBinary(peer, msg.binary);
      } else {
        engine.onText(peer, msg.text);
      }
    };
    link.connectTimeout = Timer(const Duration(seconds: 15), () {
      if (!link.isOpen) _down(link);
    });
    return link;
  }

  Future<void> _startOffer(String peer) async {
    final sid = newId();
    final link = await _createLink(peer, sid);
    final offer = await link.pc.createOffer({});
    await link.pc.setLocalDescription(offer);
    await signaling.send(peer, 'p2p-offer', {'sid': sid, 'sdp': offer.sdp});
  }

  Future<void> _onSignal(Signal s) async {
    try {
      switch (s.type) {
        case 'p2p-hello':
          if (me.compareTo(s.from) < 0) await _startOffer(s.from);
        case 'p2p-offer':
          await _onOffer(s);
        case 'p2p-answer':
          await _onAnswer(s);
        case 'p2p-ice':
          await _onIce(s);
        case 'p2p-bye':
          final l = _links[s.from];
          if (l != null && l.sessionId == s.body['sid']) _down(l, retry: false);
      }
    } catch (e) {
      log('peer', 'signal ${s.type} failed: $e');
    }
  }

  Future<void> _onOffer(Signal s) async {
    final sid = s.body['sid'];
    final sdp = s.body['sdp'];
    if (sid is! String || sdp is! String) return;
    final link = await _createLink(s.from, sid);
    await link.pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    link.readRemoteSdp(sdp);
    link.remoteDescSet = true;
    await _drainIce(link);
    final answer = await link.pc.createAnswer({});
    await link.pc.setLocalDescription(answer);
    await signaling.send(s.from, 'p2p-answer', {'sid': sid, 'sdp': answer.sdp});
  }

  Future<void> _onAnswer(Signal s) async {
    final link = _links[s.from];
    final sdp = s.body['sdp'];
    if (link == null || link.sessionId != s.body['sid'] || sdp is! String || link.remoteDescSet) return;
    await link.pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
    link.readRemoteSdp(sdp);
    link.remoteDescSet = true;
    await _drainIce(link);
  }

  Future<void> _onIce(Signal s) async {
    final sid = s.body['sid'];
    if (sid is! String) return;
    final link = _links[s.from];
    if (link == null || link.sessionId != sid) {
      final buf = _earlyIce.putIfAbsent(sid, () => []);
      if (buf.length < 60) buf.add(s.body);
      return;
    }
    final c = _candidate(s.body);
    if (c == null) return;
    if (link.remoteDescSet) {
      await link.pc.addCandidate(c);
    } else {
      link.pendingIce.add(c);
    }
  }

  RTCIceCandidate? _candidate(Map<String, dynamic> b) {
    final c = b['c'];
    if (c is! String) return null;
    final idx = b['i'];
    return RTCIceCandidate(c, b['m'] as String?, idx is int ? idx : null);
  }

  Future<void> _drainIce(PeerLink link) async {
    final early = _earlyIce.remove(link.sessionId) ?? const [];
    for (final b in early) {
      final c = _candidate(b);
      if (c != null) link.pendingIce.add(c);
    }
    for (final c in link.pendingIce) {
      try {
        await link.pc.addCandidate(c);
      } catch (_) {}
    }
    link.pendingIce.clear();
  }

  void _down(PeerLink link, {bool retry = true}) {
    if (link.closed) return;
    final peer = link.peerId;
    unawaited(link.close());
    if (_links[peer] == link) {
      _links.remove(peer);
      unawaited(engine.detach(peer));
      _emit();
      if (retry) {
        _failures[peer] = (_failures[peer] ?? 0) + 1;
        _scheduleRetry(peer);
      }
    }
  }

  void _scheduleRetry(String peer) {
    _retry[peer]?.cancel();
    final n = _failures[peer] ?? 1;
    final base = AppConfig.minBackoff.inMilliseconds * math.pow(2, math.min(n, 6));
    final ms = math.min(base.toInt(), AppConfig.maxBackoff.inMilliseconds) + math.Random().nextInt(1000);
    _retry[peer] = Timer(Duration(milliseconds: ms), () {
      if (_active && presence.isReachable(peer)) ensureConnected(peer);
    });
  }

  /// Is the selected ICE path going through a TURN relay?
  static Future<bool> isRelayed(RTCPeerConnection pc) async {
    try {
      final stats = await pc.getStats();
      String? localId;
      for (final r in stats) {
        if (r.type == 'candidate-pair' &&
            (r.values['state'] == 'succeeded') &&
            (r.values['nominated'] == true || r.values['selected'] == true)) {
          localId = r.values['localCandidateId'] as String?;
          break;
        }
      }
      if (localId == null) return false;
      for (final r in stats) {
        if (r.id == localId) return r.values['candidateType'] == 'relay';
      }
    } catch (_) {}
    return false;
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    for (final t in _retry.values) {
      t.cancel();
    }
    for (final l in _links.values.toList()) {
      await l.close();
    }
    _links.clear();
    await _states.close();
  }
}
