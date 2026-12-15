import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../data/models/models.dart';
import '../transfer/protocol.dart';

/// Local-only media storage. Nothing here is ever uploaded anywhere.
///
/// Layout under the app's private documents dir:
///   media/images, media/videos, media/audio, media/docs  — complete files
///   media/.partial/<messageId>.part                       — in-progress receives
class MediaStore {
  MediaStore(this.root);

  /// e.g. <app documents>/media
  final Directory root;

  static const _channel = MethodChannel('raabta/storage');

  Directory dirFor(MessageKind kind) {
    final sub = switch (kind) {
      MessageKind.image => 'images',
      MessageKind.video => 'videos',
      MessageKind.voice || MessageKind.audio => 'audio',
      _ => 'docs',
    };
    return Directory(p.join(root.path, sub));
  }

  Directory get partialDir => Directory(p.join(root.path, '.partial'));

  Future<void> init() async {
    for (final k in [MessageKind.image, MessageKind.video, MessageKind.audio, MessageKind.document]) {
      await dirFor(k).create(recursive: true);
    }
    await partialDir.create(recursive: true);
  }

  String partPath(String messageId) => p.join(partialDir.path, '$messageId.part');

  /// Final, collision-free path for a received/imported file.
  String finalPath(MessageKind kind, String messageId, String fileName) {
    final safe = sanitizeFileName(fileName);
    final prefix = messageId.substring(0, 8);
    return p.join(dirFor(kind).path, '${prefix}_$safe');
  }

  /// Copies a picked/recorded file into app storage (so it survives cache
  /// cleanup) and returns path, size and SHA-256 computed by streaming.
  Future<({String path, int size, String sha256})> importOutgoing(
      String sourcePath, MessageKind kind, String messageId, String fileName) async {
    final dest = finalPath(kind, messageId, fileName);
    final src = File(sourcePath);
    if (p.canonicalize(src.path) != p.canonicalize(dest)) {
      await src.copy(dest);
    }
    final f = File(dest);
    return (path: dest, size: await f.length(), sha256: await sha256OfFile(dest));
  }

  static Future<String> sha256OfFile(String path) async {
    final digest = await sha256.bind(File(path).openRead()).first;
    return digest.toString();
  }

  /// Free bytes on the data partition, or null if unknown.
  Future<int?> freeBytes() async {
    try {
      final v = await _channel.invokeMethod<dynamic>('freeBytes');
      if (v is int) return v;
      if (v is num) return v.toInt();
    } catch (_) {}
    return null;
  }

  Future<void> deleteIfExists(String? path) async {
    if (path == null) return;
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  /// Removes partial files that no transfer row references any more.
  Future<int> cleanOrphanParts(Set<String> activeMessageIds) async {
    var n = 0;
    if (!await partialDir.exists()) return 0;
    await for (final e in partialDir.list()) {
      if (e is File && e.path.endsWith('.part')) {
        final id = p.basenameWithoutExtension(e.path);
        if (!activeMessageIds.contains(id)) {
          await e.delete();
          n++;
        }
      }
    }
    return n;
  }
}
