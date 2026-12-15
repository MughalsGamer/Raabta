import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../services/rtc/call_service.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

class CallScreen extends ConsumerStatefulWidget {
  const CallScreen({super.key, required this.calls});
  final CallService calls;

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen> {
  final _local = RTCVideoRenderer();
  final _remote = RTCVideoRenderer();
  bool _renderersReady = false;
  Timer? _tick;
  String _name = 'Friend';
  String? _photo;

  CallService get c => widget.calls;

  @override
  void initState() {
    super.initState();
    _initRenderers();
    c.addListener(_onChange);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && c.phase == CallPhase.active) setState(() {});
    });
    _loadName();
  }

  Future<void> _loadName() async {
    final s = ref.read(currentSessionProvider);
    final peer = c.peerId;
    if (s == null || peer == null) return;
    final u = await s.users.get(peer);
    if (mounted && u != null) {
      setState(() {
        _name = u.displayName;
        _photo = u.photoPath;
      });
    }
  }

  Future<void> _initRenderers() async {
    await _local.initialize();
    await _remote.initialize();
    _renderersReady = true;
    _onChange();
  }

  void _onChange() {
    if (!mounted) return;
    if (_renderersReady) {
      if (_local.srcObject != c.localStream) _local.srcObject = c.localStream;
      if (_remote.srcObject != c.remoteStream) _remote.srcObject = c.remoteStream;
    }
    if (c.phase == CallPhase.idle) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    _tick?.cancel();
    _local.srcObject = null;
    _remote.srcObject = null;
    _local.dispose();
    _remote.dispose();
    super.dispose();
  }

  String get _status {
    switch (c.phase) {
      case CallPhase.outgoing:
        return 'Ringing…';
      case CallPhase.incoming:
        return c.video ? 'Incoming video call' : 'Incoming voice call';
      case CallPhase.connecting:
        return 'Connecting…';
      case CallPhase.active:
        final d = c.startedAt == null ? Duration.zero : DateTime.now().difference(c.startedAt!);
        return formatDuration(d);
      case CallPhase.ended:
        return c.endReason ?? 'Call ended';
      case CallPhase.idle:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final showVideo = c.video && c.remoteStream != null && c.phase == CallPhase.active;
    return PopScope(
      canPop: !c.busy,
      child: Scaffold(
        backgroundColor: showVideo ? const Color(0xFF101718) : RaabtaColors.tealDark,
        body: Stack(
          children: [
            if (showVideo)
              Positioned.fill(
                child: RTCVideoView(_remote, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
              ),
            SafeArea(
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.lock_outline, size: 14, color: Color(0xFFD6EBDC)),
                    const SizedBox(width: 6),
                    Text('End-to-end encrypted${c.relayed ? ' · relay (TURN)' : ''}',
                        style: const TextStyle(color: Color(0xFFD6EBDC), fontSize: 12.5)),
                  ]),
                  if (!showVideo) ...[
                    const Spacer(),
                    Avatar(name: _name, size: 128, photoPath: _photo),
                    const SizedBox(height: 20),
                  ] else
                    const SizedBox(height: 16),
                  Text(_name, style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(_status, style: const TextStyle(color: Color(0xFFE2F0E6), fontSize: 16)),
                  const Spacer(),
                  if (c.phase == CallPhase.incoming) _incomingButtons() else _controls(),
                  const SizedBox(height: 32),
                ],
              ),
            ),
            if (c.video && c.localStream != null && !c.cameraOff)
              Positioned(
                right: 16,
                top: 90,
                width: 108,
                height: 160,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: RTCVideoView(_local, mirror: true, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _incomingButtons() {
    return Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
      _round(Icons.call_end, 'Reject', const Color(0xFFD92D20), c.reject, size: 72),
      _round(c.video ? Icons.videocam : Icons.call, 'Answer', const Color(0xFF22A06B), c.accept, size: 72),
    ]);
  }

  Widget _controls() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.fromLTRB(12, 18, 12, 18),
      decoration: BoxDecoration(color: const Color(0xCC3A2A78), borderRadius: BorderRadius.circular(28)),
      child: Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          _round(c.speakerOn ? Icons.volume_up : Icons.volume_down, 'Speaker', null, c.toggleSpeaker, active: c.speakerOn),
          if (c.video) _round(c.cameraOff ? Icons.videocam_off : Icons.videocam, 'Camera', null, c.toggleCamera, active: !c.cameraOff),
          if (c.video) _round(Icons.cameraswitch_outlined, 'Flip', null, c.switchCamera),
          _round(c.micMuted ? Icons.mic_off : Icons.mic, c.micMuted ? 'Unmute' : 'Mute', null, c.toggleMute, active: c.micMuted),
        ]),
        const SizedBox(height: 18),
        _round(Icons.call_end, 'End call', const Color(0xFFD92D20), () => c.hangUp(), size: 68, showLabel: false),
      ]),
    );
  }

  Widget _round(IconData icon, String label, Color? bg, VoidCallback onTap,
      {double size = 56, bool active = false, bool showLabel = true}) {
    final background = bg ?? (active ? Colors.white : const Color(0xFF1E5C3A));
    final fg = bg != null ? Colors.white : (active ? RaabtaColors.tealDark : Colors.white);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Semantics(
        button: true,
        label: label,
        child: Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(width: size, height: size, child: Icon(icon, color: fg, size: size * 0.45)),
          ),
        ),
      ),
      if (showLabel) ...[
        const SizedBox(height: 8),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
      ],
    ]);
  }
}
