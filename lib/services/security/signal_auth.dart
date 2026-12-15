import '../../core/config.dart';

/// Canonical byte string that is signed for each signaling message.
/// Binding from/to/type/ts/nonce prevents re-targeting and replay.
String canonicalSignal({
  required String from,
  required String to,
  required String type,
  required int ts,
  required String nonce,
  required String body,
}) =>
    'raabta-signal-v1\n$from\n$to\n$type\n$ts\n$nonce\n$body';

/// Rejects stale or already-seen signals.
class ReplayGuard {
  ReplayGuard({this.maxAge = AppConfig.signalMaxAge});

  final Duration maxAge;
  final Map<String, int> _seen = {};

  bool accept(String nonce, int ts, {int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if ((now - ts).abs() > maxAge.inMilliseconds) return false;
    if (_seen.containsKey(nonce)) return false;
    _seen[nonce] = ts;
    if (_seen.length > 2000) {
      final cutoff = now - maxAge.inMilliseconds;
      _seen.removeWhere((_, t) => t < cutoff);
    }
    return true;
  }
}
