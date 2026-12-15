import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/log.dart';
import '../../data/models/models.dart';
import '../../data/repositories/user_repository.dart';
import '../firebase/directory_service.dart';
import '../transfer/protocol.dart';
import '../transfer/transfer_engine.dart';

/// Profile photos WITHOUT cloud storage.
///
/// Only the SHA-256 of your photo is published in /members/{uid}/photoHash.
/// When two friends are connected P2P and one has an outdated copy, it sends
/// `avatar-req`; the owner answers with the (small, pre-compressed) JPEG over
/// the encrypted DataChannel. The receiver checks the hash before saving.
class AvatarService {
  AvatarService({
    required this.me,
    required this.dir,
    required this.users,
    required this.directory,
    required this.engine,
  });

  final String me;
  final Directory dir; // <app docs>/media/avatars
  final UserRepository users;
  final DirectoryService directory;
  final TransferEngine engine;

  /// Max size of a profile photo after picker compression.
  static const maxBytes = 180 * 1024;

  final Map<String, int> _requestedAt = {};
  StreamSubscription<List<UserProfile>>? _sub;

  Future<void> init() async {
    await dir.create(recursive: true);
    // Ask for photos that changed while we were already connected.
    _sub = users.watchAll().listen((list) {
      for (final u in list) {
        if (u.id != me && u.needsPhoto && engine.isOpen(u.id)) request(u.id, u.photoHash!);
      }
    });
  }

  String _hash(List<int> bytes) => sha256.convert(bytes).toString();

  /// Saves a picked (already resized) image as my profile photo.
  Future<void> setMyPhoto(String sourcePath) async {
    final bytes = await File(sourcePath).readAsBytes();
    if (bytes.length > maxBytes) {
      throw StateError('Photo is too large (${bytes.length ~/ 1024} KB) — pick another');
    }
    final hash = _hash(bytes);
    final dest = p.join(dir.path, 'me_${hash.substring(0, 12)}.jpg');
    await File(dest).writeAsBytes(bytes, flush: true);
    final old = await users.get(me);
    await users.setLocalPhoto(me, path: dest, hash: hash);
    if (old?.photoPath != null && old!.photoPath != dest) {
      try {
        await File(old.photoPath!).delete();
      } catch (_) {}
    }
    await directory.updateMyPhotoHash(hash);
  }

  Future<void> removeMyPhoto() async {
    final old = await users.get(me);
    await users.setLocalPhoto(me, path: null, hash: null);
    if (old?.photoPath != null) {
      try {
        await File(old!.photoPath!).delete();
      } catch (_) {}
    }
    await directory.updateMyPhotoHash(null);
  }

  /// Called by the engine whenever a P2P link opens.
  Future<void> onPeerConnected(String peer) async {
    final u = await users.get(peer);
    if (u != null && u.needsPhoto) request(peer, u.photoHash!);
  }

  void request(String peer, String hash) {
    final key = '$peer:$hash';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_requestedAt[key] ?? 0) < 60 * 1000) return;
    _requestedAt[key] = now;
    engine.sendRaw(peer, T.avatarReq, {'hash': hash});
  }

  /// Handles avatar envelopes from [peer].
  Future<bool> handle(String peer, Map<String, dynamic> env) async {
    switch (env['t']) {
      case T.avatarReq:
        final mine = await users.get(me);
        final path = mine?.photoPath;
        if (path == null || mine?.photoLocalHash == null) return true;
        final file = File(path);
        if (!await file.exists()) return true;
        final bytes = await file.readAsBytes();
        if (bytes.length > maxBytes) return true;
        engine.sendRaw(peer, T.avatar, {'hash': mine!.photoLocalHash, 'data': base64Encode(bytes)});
        return true;
      case T.avatar:
        final hash = env['hash'];
        final data = env['data'];
        if (!isSha256Hex(hash) || data is! String || data.length > maxBytes * 4 ~/ 3 + 8) return true;
        final u = await users.get(peer);
        if (u == null || u.photoHash != hash) return true; // only the advertised photo
        final bytes = base64Decode(data);
        if (_hash(bytes) != hash) {
          log('avatar', 'hash mismatch from $peer');
          return true;
        }
        final dest = p.join(dir.path, '${peer}_${(hash as String).substring(0, 12)}.jpg');
        await File(dest).writeAsBytes(bytes, flush: true);
        if (u.photoPath != null && u.photoPath != dest) {
          try {
            await File(u.photoPath!).delete();
          } catch (_) {}
        }
        await users.setLocalPhoto(peer, path: dest, hash: hash);
        return true;
    }
    return false;
  }

  Future<void> dispose() async {
    await _sub?.cancel();
  }
}
