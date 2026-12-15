import 'dart:convert';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where long-term secrets live. On Android this is the Keystore-backed
/// EncryptedSharedPreferences; tests use an in-memory map.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSecretStore implements SecretStore {
  static const _s = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// Device identity: an Ed25519 key pair generated on the phone.
///
/// The private seed never leaves the device (secure storage). The public key
/// is published in /members/{uid}/signPub and pinned by friends (TOFU).
/// It signs every signaling message, which authenticates the WebRTC DTLS
/// fingerprints inside the SDP — that is what makes the DataChannel and
/// call media end-to-end encrypted between the two phones, rather than
/// merely "encrypted to whoever answered the signaling".
class IdentityService {
  IdentityService(this._store);

  final SecretStore _store;
  static final Ed25519 _algo = Ed25519();

  SimpleKeyPair? _keyPair;
  String? _publicKeyB64;

  String get publicKeyB64 {
    final k = _publicKeyB64;
    if (k == null) throw StateError('IdentityService.init() not called');
    return k;
  }

  Future<void> init(String uid) async {
    final storeKey = 'ed25519_seed_$uid';
    final seedB64 = await _store.read(storeKey);
    if (seedB64 != null) {
      _keyPair = await _algo.newKeyPairFromSeed(base64Decode(seedB64));
    } else {
      final kp = await _algo.newKeyPair();
      final seed = await kp.extractPrivateKeyBytes();
      await _store.write(storeKey, base64Encode(seed));
      _keyPair = kp;
    }
    final pub = await _keyPair!.extractPublicKey();
    _publicKeyB64 = base64Encode(pub.bytes);
  }

  Future<String> sign(String message) async {
    final kp = _keyPair;
    if (kp == null) throw StateError('IdentityService.init() not called');
    final sig = await _algo.sign(utf8.encode(message), keyPair: kp);
    return base64Encode(sig.bytes);
  }

  static Future<bool> verify(String message, String signatureB64, String publicKeyB64) async {
    try {
      final pub = SimplePublicKey(base64Decode(publicKeyB64), type: KeyPairType.ed25519);
      final sig = Signature(base64Decode(signatureB64), publicKey: pub);
      return await _algo.verify(utf8.encode(message), signature: sig);
    } catch (_) {
      return false;
    }
  }

  /// 60-digit safety number both friends can compare in person.
  /// Same result on both phones because inputs are sorted.
  static String safetyNumber(String uidA, String pubA, String uidB, String pubB) {
    final parts = ['$uidA:$pubA', '$uidB:$pubB']..sort();
    final digest = hash.sha512.convert(utf8.encode(parts.join('|'))).bytes;
    final groups = <String>[];
    for (var i = 0; i < 12; i++) {
      var v = 0;
      for (var j = 0; j < 5; j++) {
        v = (v << 8) | digest[i * 5 + j];
      }
      groups.add((v % 100000).toString().padLeft(5, '0'));
    }
    return groups.join(' ');
  }
}
