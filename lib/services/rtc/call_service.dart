import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/config.dart';
import '../../core/ids.dart';
import '../../core/log.dart';
import '../firebase/presence_service.dart';
import '../firebase/signaling_service.dart';
import 'peer_manager.dart';

enum CallPhase { idle, outgoing, incoming, connecting, active, ended }

/// 1:1 audio/video calls on their own RTCPeerConnection (media is
/// DTLS-SRTP encrypted; fingerprints are authenticated by the signed SDP).
class CallService extends ChangeNotifier {
  CallService({
    required this.me,
    required this.signaling,
    required this.presence,
    required this.allowRelay,
    required this.onCallLog,
    this.isBlocked,
  });

  /// Calls from blocked people are ignored (they just don't get an answer).
  final Future<bool> Function(String peer)? isBlocked;

  final String me;
  final SignalingService signaling;
  final PresenceService presence;
  final Future<bool> Function() allowRelay;

  /// Writes a system line into the 1:1 chat ("Video call · 3:12", "Missed call").
  final Future<void> Function(String peer, String text, {required bool outgoing, required bool missed}) onCallLog;

  CallPhase phase = CallPhase.idle;
  String? peerId;
  String? callId;
  bool video = false;
  bool micMuted = false;
  bool cameraOff = false;
  bool speakerOn = false;
  bool relayed = false;
  String? endReason;
  DateTime? startedAt;

  MediaStream? localStream;
  MediaStream? remoteStream;

  RTCPeerConnection? _pc;
  String? _pendingOfferSdp;
  bool _remoteSet = false;
  final List<RTCIceCandidate> _pendingIce = [];
  Timer? _ringTimer;
  Timer? _statsTimer;
  StreamSubscription<Signal>? _sub;

  void start() {
    _sub = signaling.incoming.listen(_onSignal);
  }

  bool get busy => phase != CallPhase.idle && phase != CallPhase.ended;

  Future<void> startCall(String peer, {required bool withVideo}) async {
    if (busy) return;
    _reset();
    peerId = peer;
    callId = newId();
    video = withVideo;
    speakerOn = withVideo;
    phase = CallPhase.outgoing;
    notifyListeners();
    try {
      await _openMedia();
      await _createPc();
      final offer = await _pc!.createOffer({});
      await _pc!.setLocalDescription(offer);
      await signaling.send(peer, 'call-offer', {'callId': callId, 'sdp': offer.sdp, 'video': withVideo});
      if (!presence.isReachable(peer)) await signaling.sendWake(peer, kind: 'call');
      _ringTimer = Timer(const Duration(seconds: 45), () => hangUp(reason: 'No answer'));
    } catch (e) {
      log('call', 'start failed: $e');
      await _finish('Couldn\'t start call (camera/mic permission?)');
    }
  }

  Future<void> accept() async {
    if (phase != CallPhase.incoming || _pendingOfferSdp == null) return;
    _ringTimer?.cancel();
    phase = CallPhase.connecting;
    notifyListeners();
    try {
      await _openMedia();
      await _createPc();
      await _pc!.setRemoteDescription(RTCSessionDescription(_pendingOfferSdp, 'offer'));
      _remoteSet = true;
      await _drainIce();
      final answer = await _pc!.createAnswer({});
      await _pc!.setLocalDescription(answer);
      await signaling.send(peerId!, 'call-answer', {'callId': callId, 'sdp': answer.sdp});
    } catch (e) {
      log('call', 'accept failed: $e');
      await signaling.send(peerId!, 'call-end', {'callId': callId}).catchError((_) {});
      await _finish('Couldn\'t connect call (camera/mic permission?)');
    }
  }

  Future<void> reject() async {
    if (phase != CallPhase.incoming) return;
    await signaling.send(peerId!, 'call-reject', {'callId': callId}).catchError((_) {});
    await onCallLog(peerId!, video ? 'Video call (declined)' : 'Voice call (declined)', outgoing: false, missed: true);
    await _finish('Reject');
  }

  Future<void> hangUp({String reason = 'Call ended'}) async {
    if (!busy) return;
    final p = peerId;
    if (p != null) {
      await signaling.send(p, 'call-end', {'callId': callId}).catchError((_) {});
      await _log(outgoingSide: phase == CallPhase.outgoing || startedAt != null, missedOutgoing: startedAt == null);
    }
    await _finish(reason);
  }

  Future<void> _log({required bool outgoingSide, required bool missedOutgoing}) async {
    final p = peerId;
    if (p == null) return;
    final kind = video ? 'Video call' : 'Voice call';
    if (startedAt != null) {
      final d = DateTime.now().difference(startedAt!);
      final m = d.inMinutes;
      final s = (d.inSeconds % 60).toString().padLeft(2, '0');
      await onCallLog(p, '$kind · $m:$s', outgoing: outgoingSide, missed: false);
    } else {
      await onCallLog(p, '$kind · no answer', outgoing: true, missed: false);
    }
  }

  void toggleMute() {
    micMuted = !micMuted;
    for (final t in localStream?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !micMuted;
    }
    notifyListeners();
  }

  void toggleCamera() {
    cameraOff = !cameraOff;
    for (final t in localStream?.getVideoTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !cameraOff;
    }
    notifyListeners();
  }

  Future<void> switchCamera() async {
    final tracks = localStream?.getVideoTracks() ?? [];
    if (tracks.isNotEmpty) await Helper.switchCamera(tracks.first);
  }

  Future<void> toggleSpeaker() async {
    speakerOn = !speakerOn;
    try {
      await Helper.setSpeakerphoneOn(speakerOn);
    } catch (_) {}
    notifyListeners();
  }

  // ---------------------------------------------------------------------------

  Future<void> _openMedia() async {
    final perms = await [Permission.microphone, if (video) Permission.camera].request();
    if (perms.values.any((st) => !st.isGranted)) {
      throw StateError('permission denied');
    }
    localStream = await navigator.mediaDevices.getUserMedia({
      'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
      'video': video
          ? {
              'facingMode': 'user',
              'width': {'ideal': 1280},
              'height': {'ideal': 720},
              'frameRate': {'ideal': 30},
            }
          : false,
    });
    notifyListeners();
  }

  Future<void> _createPc() async {
    final pc = await createPeerConnection(AppConfig.iceConfiguration(allowRelay: await allowRelay()));
    _pc = pc;
    for (final t in localStream!.getTracks()) {
      await pc.addTrack(t, localStream!);
    }
    pc.onTrack = (RTCTrackEvent e) {
      if (e.streams.isNotEmpty) {
        remoteStream = e.streams.first;
        notifyListeners();
      }
    };
    pc.onIceCandidate = (RTCIceCandidate c) {
      final p = peerId;
      if (c.candidate == null || p == null) return;
      unawaited(signaling
          .send(p, 'call-ice', {'callId': callId, 'c': c.candidate, 'm': c.sdpMid, 'i': c.sdpMLineIndex})
          .catchError((_) {}));
    };
    pc.onConnectionState = (RTCPeerConnectionState s) {
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        phase = CallPhase.active;
        startedAt ??= DateTime.now();
        _ringTimer?.cancel();
        try {
          Helper.setSpeakerphoneOn(speakerOn);
        } catch (_) {}
        _statsTimer ??= Timer.periodic(const Duration(seconds: 5), (_) async {
          final pcNow = _pc;
          if (pcNow == null) return;
          final r = await PeerManager.isRelayed(pcNow);
          if (r != relayed) {
            relayed = r;
            notifyListeners();
          }
        });
        notifyListeners();
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        hangUp(reason: 'Connection lost');
      }
    };
  }

  Future<void> _drainIce() async {
    for (final c in _pendingIce) {
      try {
        await _pc?.addCandidate(c);
      } catch (_) {}
    }
    _pendingIce.clear();
  }

  Future<void> _onSignal(Signal s) async {
    if (!s.type.startsWith('call-')) return;
    final cid = s.body['callId'];
    if (cid is! String) return;
    try {
      switch (s.type) {
        case 'call-offer':
          final sdp = s.body['sdp'];
          if (sdp is! String) return;
          if (await (isBlocked?.call(s.from) ?? Future.value(false))) return;
          if (busy) {
            await signaling.send(s.from, 'call-busy', {'callId': cid});
            return;
          }
          _reset();
          peerId = s.from;
          callId = cid;
          video = s.body['video'] == true;
          speakerOn = video;
          _pendingOfferSdp = sdp;
          phase = CallPhase.incoming;
          _ringTimer = Timer(const Duration(seconds: 45), () async {
            if (phase == CallPhase.incoming) {
              await onCallLog(s.from, video ? 'Missed video call' : 'Missed voice call', outgoing: false, missed: true);
              await _finish('Missed call');
            }
          });
          notifyListeners();
        case 'call-answer':
          if (cid != callId || phase != CallPhase.outgoing) return;
          final sdp = s.body['sdp'];
          if (sdp is! String) return;
          phase = CallPhase.connecting;
          notifyListeners();
          await _pc?.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
          _remoteSet = true;
          await _drainIce();
        case 'call-ice':
          if (cid != callId) return;
          final c = s.body['c'];
          if (c is! String) return;
          final idx = s.body['i'];
          final cand = RTCIceCandidate(c, s.body['m'] as String?, idx is int ? idx : null);
          if (_remoteSet && _pc != null) {
            await _pc!.addCandidate(cand);
          } else {
            _pendingIce.add(cand);
          }
        case 'call-reject':
        case 'call-busy':
          if (cid != callId) return;
          await onCallLog(peerId!, s.type == 'call-busy' ? 'Call: friend was busy' : 'Call declined',
              outgoing: true, missed: false);
          await _finish(s.type == 'call-busy' ? 'Busy' : 'Reject');
        case 'call-end':
          if (cid != callId) return;
          if (phase == CallPhase.incoming) {
            await onCallLog(s.from, video ? 'Missed video call' : 'Missed voice call', outgoing: false, missed: true);
          } else if (startedAt != null) {
            await _log(outgoingSide: false, missedOutgoing: false);
          }
          await _finish('Call ended');
      }
    } catch (e) {
      log('call', 'signal ${s.type} error: $e');
    }
  }

  void _reset() {
    endReason = null;
    startedAt = null;
    micMuted = false;
    cameraOff = false;
    relayed = false;
    _remoteSet = false;
    _pendingIce.clear();
    _pendingOfferSdp = null;
  }

  Future<void> _finish(String reason) async {
    _ringTimer?.cancel();
    _statsTimer?.cancel();
    _statsTimer = null;
    endReason = reason;
    phase = CallPhase.ended;
    notifyListeners();
    try {
      for (final t in localStream?.getTracks() ?? <MediaStreamTrack>[]) {
        await t.stop();
      }
      await localStream?.dispose();
    } catch (_) {}
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    localStream = null;
    remoteStream = null;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (phase == CallPhase.ended) {
      phase = CallPhase.idle;
      peerId = null;
      callId = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ringTimer?.cancel();
    _statsTimer?.cancel();
    _pc?.close();
    super.dispose();
  }
}
