import 'package:flutter_test/flutter_test.dart';
import 'package:raabta/services/security/identity_service.dart';
import 'package:raabta/services/security/signal_auth.dart';

void main() {
  test('identity key persists across restarts', () async {
    final store = MemorySecretStore();
    final a = IdentityService(store);
    await a.init('alice');
    final again = IdentityService(store);
    await again.init('alice');
    expect(again.publicKeyB64, a.publicKeyB64);
  });

  test('signed signal verifies; tampering, wrong key and retargeting fail', () async {
    final alice = IdentityService(MemorySecretStore());
    final mallory = IdentityService(MemorySecretStore());
    await alice.init('alice');
    await mallory.init('mallory');

    final msg = canonicalSignal(from: 'alice', to: 'bob', type: 'p2p-offer', ts: 1, nonce: 'n1', body: '{"sdp":"x"}');
    final sig = await alice.sign(msg);
    expect(await IdentityService.verify(msg, sig, alice.publicKeyB64), isTrue);

    final tampered = canonicalSignal(from: 'alice', to: 'bob', type: 'p2p-offer', ts: 1, nonce: 'n1', body: '{"sdp":"y"}');
    expect(await IdentityService.verify(tampered, sig, alice.publicKeyB64), isFalse);

    final retargeted = canonicalSignal(from: 'alice', to: 'carol', type: 'p2p-offer', ts: 1, nonce: 'n1', body: '{"sdp":"x"}');
    expect(await IdentityService.verify(retargeted, sig, alice.publicKeyB64), isFalse);

    expect(await IdentityService.verify(msg, sig, mallory.publicKeyB64), isFalse);
    expect(await IdentityService.verify(msg, 'garbage', alice.publicKeyB64), isFalse);
  });

  test('replay guard rejects repeats and stale signals', () {
    final g = ReplayGuard(maxAge: const Duration(minutes: 2));
    const now = 1000000000;
    expect(g.accept('a', now, nowMs: now), isTrue);
    expect(g.accept('a', now, nowMs: now), isFalse, reason: 'replay');
    expect(g.accept('b', now - 3 * 60 * 1000, nowMs: now), isFalse, reason: 'stale');
    expect(g.accept('c', now + 3 * 60 * 1000, nowMs: now), isFalse, reason: 'future');
  });

  test('safety number is identical on both phones', () {
    final x = IdentityService.safetyNumber('alice', 'KEYA', 'bob', 'KEYB');
    final y = IdentityService.safetyNumber('bob', 'KEYB', 'alice', 'KEYA');
    expect(x, y);
    expect(x.split(' ').length, 12);
    expect(IdentityService.safetyNumber('alice', 'KEYA', 'bob', 'OTHER'), isNot(x));
  });
}
