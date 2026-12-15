/// App-wide configuration. Nothing secret is hardcoded here.
///
/// TURN credentials are passed at build time:
///   flutter run --dart-define=TURN_URL=turn:turn.example.com:3478 \
///               --dart-define=TURN_USERNAME=raabta \
///               --dart-define=TURN_CREDENTIAL=xxxx
/// (or put them in a local, git-ignored `dart_defines.json` and use
///  `--dart-define-from-file=dart_defines.json`).
class AppConfig {
  AppConfig._();

  static const String turnUrl = String.fromEnvironment('TURN_URL');
  static const String turnUsername = String.fromEnvironment('TURN_USERNAME');
  static const String turnCredential = String.fromEnvironment('TURN_CREDENTIAL');

  static const List<String> stunUrls = [
    'stun:stun.l.google.com:19302',
    'stun:stun1.l.google.com:19302',
    'stun:stun.cloudflare.com:3478',
  ];

  static bool get hasTurn => turnUrl.isNotEmpty;

  /// ICE configuration for RTCPeerConnection.
  /// [allowRelay] = false means TURN is not offered even if configured.
  static Map<String, dynamic> iceConfiguration({bool allowRelay = true}) {
    final servers = <Map<String, dynamic>>[
      {'urls': stunUrls},
    ];
    if (allowRelay && hasTurn) {
      servers.add({
        'urls': turnUrl.split(','),
        'username': turnUsername,
        'credential': turnCredential,
      });
    }
    return {
      'iceServers': servers,
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 2,
      'bundlePolicy': 'max-bundle',
      'rtcpMuxPolicy': 'require',
    };
  }

  // ---- File transfer -------------------------------------------------------

  /// Chunk payload size. 16 KB is safe across all WebRTC implementations;
  /// larger chunks (up to 64 KB) work between modern libwebrtc peers.
  static const int defaultChunkSize = 16 * 1024;
  static const int maxChunkSize = 64 * 1024;

  /// Flow-control window: max chunks in flight before receiver ack.
  static const int chunkWindow = 64;

  /// Receiver acknowledges every N chunks.
  static const int ackEvery = 16;

  /// Application-level limits (configurable defaults, not protocol limits).
  static const Map<String, int> defaultLimitsBytes = {
    'image': 25 * 1024 * 1024,
    'voice': 50 * 1024 * 1024,
    'audio': 100 * 1024 * 1024,
    'video': 500 * 1024 * 1024,
    'document': 500 * 1024 * 1024,
  };

  /// Keep this much free space after receiving a file.
  static const int minFreeSpaceBytes = 200 * 1024 * 1024;

  /// Default retention of the sender's copy of delivered media (days, 0 = keep).
  static const int defaultRetentionDays = 30;

  // ---- Signaling ------------------------------------------------------------

  /// Signals older than this are rejected (replay protection).
  static const Duration signalMaxAge = Duration(minutes: 2);

  /// Reconnect backoff.
  static const Duration minBackoff = Duration(seconds: 1);
  static const Duration maxBackoff = Duration(seconds: 45);
}
