import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../data/models/models.dart';
import '../../data/repositories/chat_repository.dart';
import '../../data/repositories/user_repository.dart';
import '../firebase/directory_service.dart';
import '../transfer/protocol.dart';
import '../transfer/transfer_engine.dart';

/// Profile and group photos WITHOUT cloud storage.
///
/// Only the SHA-256 of a photo is published in Firebase
/// (/members/{uid}/photoHash, /groups/{gid}/photoHash). The photo itself is
/// saved on each phone. When two friends connect and one has an outdated
/// copy, it sends `avatar-req`; the other answers with the JPEG in small
/// `avatar-part` pieces (a WebRTC message can't be bigger than ~64 KB).
/// The receiver checks the hash before saving, so nobody can swap a photo.
class AvatarService {
  AvatarService({
    required this.me,
    required this.dir,
    required this.users,
    required this.chats,
    required this.directory,
    required this.engine,
  });

  final String me;
  final Directory dir; // <app docs>/media/avatars
  final UserRepository users;
  final ChatRepository chats;
  final DirectoryService directory;
  final TransferEngine engine;

  /// Max size of a photo after cropping/compression.
  static const maxBytes = 256 * 1024;

  /// Base64 characters per piece (~9 KB of photo) — well under any
  /// WebRTC message size limit.
  static const partChars = 12000;

  final Map<String, int> _requestedAt = {};
  final Map<String, List<String?>> _incoming = {};
  final List<StreamSubscription> _subs = [];

  Future<void> init() async {
    await dir.create(recursive: true);
    // Photos that changed while we were already connected.
    _subs.add(users.watchAll().listen((list) {
      for (final u in list) {
        if (u.id != me && u.needsPhoto && engine.isOpen(u.id)) request(u.id, u.photoHash!);
      }
    }));
    _subs.add(chats.watchList().listen((_) => unawaited(_requestGroupPhotos())));
  }

  String _hash(List<int> bytes) => sha256.convert(bytes).toString();

  // ---------------------------------------------------------------------------
  // My photo

  Future<void> setMyPhotoBytes(Uint8List bytes) async {
    if (bytes.length > maxBytes) throw StateError('Photo is too large (${bytes.length ~/ 1024} KB)');
    final hash = _hash(bytes);
    final dest = p.join(dir.path, 'me_${hash.substring(0, 12)}.jpg');
    await File(dest).writeAsBytes(bytes, flush: true);
    final old = await users.get(me);
    await users.setLocalPhoto(me, path: dest, hash: hash);
    if (old?.photoPath != null && old!.photoPath != dest) await _deleteQuietly(old.photoPath!);
    await directory.updateMyPhotoHash(hash);
  }

  Future<void> setMyPhoto(String sourcePath) async => setMyPhotoBytes(await File(sourcePath).readAsBytes());

  Future<void> removeMyPhoto() async {
    final old = await users.get(me);
    await users.setLocalPhoto(me, path: null, hash: null);
    if (old?.photoPath != null) await _deleteQuietly(old!.photoPath!);
    await directory.updateMyPhotoHash(null);
  }

  // ---------------------------------------------------------------------------
  // Group photo

  Future<void> setGroupPhotoBytes(String chatId, Uint8List bytes) async {
    if (bytes.length > maxBytes) throw StateError('Photo is too large (${bytes.length ~/ 1024} KB)');
    final hash = _hash(bytes);
    final dest = p.join(dir.path, 'g_${groupIdFromChatId(chatId)}_${hash.substring(0, 12)}.jpg');
    await File(dest).writeAsBytes(bytes, flush: true);
    final old = await chats.get(chatId);
    await chats.setGroupPhotoLocal(chatId, path: dest, hash: hash);
    if (old?.photoPath != null && old!.photoPath != dest) await _deleteQuietly(old.photoPath!);
    await directory.setGroupPhotoHash(groupIdFromChatId(chatId), hash);
  }

  Future<void> removeGroupPhoto(String chatId) async {
    final old = await chats.get(chatId);
    await chats.setGroupPhotoLocal(chatId, path: null, hash: null);
    if (old?.photoPath != null) await _deleteQuietly(old!.photoPath!);
    await directory.setGroupPhotoHash(groupIdFromChatId(chatId), null);
  }

  // ---------------------------------------------------------------------------
  // Sync

  /// Called by the engine whenever a P2P link opens.
  Future<void> onPeerConnected(String peer) async {
    final u = await users.get(peer);
    if (u != null && u.needsPhoto) request(peer, u.photoHash!);
    await _requestGroupPhotos(onlyPeer: peer);
  }

  Future<void> _requestGroupPhotos({String? onlyPeer}) async {
    try {
      for (final g in await chats.groupsNeedingPhoto()) {
        for (final m in await chats.members(g.id)) {
          if (m == me || (onlyPeer != null && m != onlyPeer) || !engine.isOpen(m)) continue;
          request(m, g.photoHash!, groupId: groupIdFromChatId(g.id));
          break; // one member is enough; others are asked if this one fails
        }
      }
    } catch (e) {
      log('avatar', 'group photo request: $e');
    }
  }

  void request(String peer, String hash, {String? groupId}) {
    final key = '$peer:$hash';
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_requestedAt[key] ?? 0) < 30 * 1000) return;
    _requestedAt[key] = now;
    engine.sendRaw(peer, T.avatarReq, {'hash': hash, if (groupId != null) 'g': groupId});
  }

  Future<void> _send(String peer, String path, String hash, String? groupId) async {
    final file = File(path);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    if (bytes.length > maxBytes || _hash(bytes) != hash) return;
    final data = base64Encode(bytes);
    final n = (data.length / partChars).ceil();
    for (var i = 0; i < n; i++) {
      final part = data.substring(i * partChars, ((i + 1) * partChars).clamp(0, data.length).toInt());
      final ok = engine.sendRaw(peer, T.avatarPart, {
        'hash': hash,
        if (groupId != null) 'g': groupId,
        'i': i,
        'n': n,
        'd': part,
      });
      if (!ok) return;
    }
  }

  /// Handles avatar envelopes from [peer]. Returns true if it was one.
  Future<bool> handle(String peer, Map<String, dynamic> env) async {
    switch (env['t']) {
      case T.avatarReq:
        final hash = env['hash'];
        if (!isSha256Hex(hash)) return true;
        final gid = env['g'];
        if (gid is String) {
          final chatId = groupChatId(gid);
          if (!await chats.isMember(chatId, peer) || !await chats.isMember(chatId, me)) return true;
          final g = await chats.get(chatId);
          if (g?.photoPath != null && g!.photoLocalHash == hash) await _send(peer, g.photoPath!, hash as String, gid);
          return true;
        }
        final mine = await users.get(me);
        if (mine?.photoPath != null && mine!.photoLocalHash == hash) {
          await _send(peer, mine.photoPath!, hash as String, null);
        }
        return true;

      case T.avatarPart:
        final hash = env['hash'];
        final i = env['i'];
        final n = env['n'];
        final d = env['d'];
        if (!isSha256Hex(hash) || i is! int || n is! int || d is! String) return true;
        if (n <= 0 || n > (maxBytes * 4 ~/ 3) ~/ partChars + 2 || i < 0 || i >= n || d.length > partChars) return true;
        final gid = env['g'];
        final key = '$peer|${gid ?? ''}|$hash';
        final parts = _incoming.putIfAbsent(key, () => List<String?>.filled(n, null));
        if (parts.length != n) {
          _incoming.remove(key);
          return true;
        }
        parts[i] = d;
        if (parts.any((x) => x == null)) return true;
        _incoming.remove(key);
        await _store(peer, hash as String, gid is String ? gid : null, parts.join());
        return true;

      case T.avatar: // older app versions: whole photo in one message
        final hash = env['hash'];
        final data = env['data'];
        if (!isSha256Hex(hash) || data is! String || data.length > maxBytes * 4 ~/ 3 + 8) return true;
        await _store(peer, hash as String, null, data);
        return true;
    }
    return false;
  }

  Future<void> _store(String peer, String hash, String? groupId, String b64) async {
    final Uint8List bytes;
    try {
      bytes = base64Decode(b64);
    } catch (_) {
      return;
    }
    if (bytes.length > maxBytes || _hash(bytes) != hash) {
      log('avatar', 'photo from $peer failed the hash check');
      return;
    }
    if (groupId != null) {
      final chatId = groupChatId(groupId);
      final g = await chats.get(chatId);
      if (g == null || g.photoHash != hash || !await chats.isMember(chatId, peer)) return;
      final dest = p.join(dir.path, 'g_${groupId}_${hash.substring(0, 12)}.jpg');
      await File(dest).writeAsBytes(bytes, flush: true);
      if (g.photoPath != null && g.photoPath != dest) await _deleteQuietly(g.photoPath!);
      await chats.setGroupPhotoLocal(chatId, path: dest, hash: hash);
      return;
    }
    final u = await users.get(peer);
    if (u == null || u.photoHash != hash) return; // only the advertised photo
    final dest = p.join(dir.path, '${peer}_${hash.substring(0, 12)}.jpg');
    await File(dest).writeAsBytes(bytes, flush: true);
    if (u.photoPath != null && u.photoPath != dest) await _deleteQuietly(u.photoPath!);
    await users.setLocalPhoto(peer, path: dest, hash: hash);
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
  }
}
