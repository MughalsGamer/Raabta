import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/config.dart';
import '../../core/ids.dart';
import '../../core/log.dart';
import '../../data/models/models.dart';
import '../../data/repositories/message_repository.dart';
import '../../data/repositories/transfer_repository.dart';
import '../platform/media_store.dart';
import 'protocol.dart';

class TypingEvent {
  TypingEvent(this.chatId, this.peerId);
  final String chatId;
  final String peerId;
}

class IncomingEvent {
  IncomingEvent(this.message);
  final Message message;
}

/// Decides whether [peer] may post into [chatId]. Injected so the engine
/// stays testable without Firebase.
typedef ChatAuthorizer = Future<bool> Function(String chatId, String peer);

/// Reliable message + file delivery over any [DataPipe].
///
/// Guarantees (as long as both apps get to run):
///  * every message has a UUID; receivers insert once and always re-ack,
///    so retries and reconnects never create duplicates;
///  * a message is "delivered" only after the receiver's ack;
///  * files stream in chunks from disk (never fully in RAM), with a sliding
///    window of [AppConfig.chunkWindow] chunks and receiver acks every
///    [AppConfig.ackEvery] chunks; transfers resume from the last
///    acknowledged chunk after a disconnect or app restart;
///  * the received file is SHA-256-verified before it becomes visible.
class TransferEngine {
  TransferEngine({
    required this.me,
    required this.messages,
    required this.transfers,
    required this.store,
    required this.authorize,
    this.isChatOpen,
    Map<String, int>? limits,
  }) : limits = limits ?? AppConfig.defaultLimitsBytes;

  final String me;
  final MessageRepository messages;
  final TransferRepository transfers;
  final MediaStore store;
  final ChatAuthorizer authorize;
  final Map<String, int> limits;
  bool Function(String chatId)? isChatOpen;

  /// Called whenever a pipe to [peer] opens (e.g. to exchange profile photos).
  void Function(String peer)? onAttach;

  /// Handles envelope types the engine does not know (e.g. avatars).
  Future<void> Function(String peer, Map<String, dynamic> env)? onCustom;

  final Map<String, DataPipe> _pipes = {};
  final Map<String, _OutSession> _out = {};
  final Map<String, _InSession> _in = {};
  final Set<String> _flushing = {};
  final Set<String> _flushAgain = {};

  final _typing = StreamController<TypingEvent>.broadcast();
  final _incoming = StreamController<IncomingEvent>.broadcast();

  Stream<TypingEvent> get typing => _typing.stream;
  Stream<IncomingEvent> get incoming => _incoming.stream;

  bool isOpen(String peer) => _pipes[peer]?.isOpen ?? false;
  Set<String> get connectedPeers => _pipes.keys.where(isOpen).toSet();

  String _key(String peer, String id) => '$peer/$id';

  // ---------------------------------------------------------------------------
  // Pipe lifecycle

  void attach(DataPipe pipe) {
    _pipes[pipe.peerId] = pipe;
    unawaited(flush(pipe.peerId));
    onAttach?.call(pipe.peerId);
  }

  /// Raw text frame to a connected peer (used by optional features).
  bool sendRaw(String peer, String type, Map<String, dynamic> fields) {
    final pipe = _pipes[peer];
    if (pipe == null || !pipe.isOpen) return false;
    pipe.sendText(encodeEnvelope(type, fields));
    return true;
  }

  /// Sends a small control envelope now, or keeps it until [peer] connects.
  /// A newer op with the same [opId] replaces an older one.
  Future<void> sendOrQueue(String peer, String opId, String type, Map<String, dynamic> fields) async {
    if (sendRaw(peer, type, fields)) return;
    await messages.addPendingOp(opId, peer, type, encodeEnvelope(type, fields));
  }

  /// "Delete for everyone" on one of my own messages.
  Future<void> deleteForEveryone(String messageId, List<String> recipients) async {
    final path = await messages.markDeleted(messageId);
    await store.deleteIfExists(path);
    for (final r in recipients) {
      await messages.addPendingOp(messageId, r, T.del, messageId);
      sendRaw(r, T.del, {'id': messageId});
    }
  }

  Future<void> detach(String peer) async {
    _pipes.remove(peer);
    for (final k in _out.keys.where((k) => k.startsWith('$peer/')).toList()) {
      final s = _out.remove(k)!;
      s.cancel();
      await transfers.update(s.messageId, peer, 'out', state: TransferState.paused, chunksDone: s.acked);
    }
    for (final k in _in.keys.where((k) => k.startsWith('$peer/')).toList()) {
      final s = _in.remove(k)!;
      await s.queue;
      await s.close();
      await transfers.update(s.messageId, peer, 'in', state: TransferState.paused, chunksDone: s.written);
    }
  }

  /// Sends everything still owed to [peer]: queued messages, file offers,
  /// and read receipts. Safe to call repeatedly.
  Future<void> flush(String peer) async {
    if (!isOpen(peer)) return;
    if (_flushing.contains(peer)) {
      _flushAgain.add(peer);
      return;
    }
    _flushing.add(peer);
    try {
      do {
        _flushAgain.remove(peer);
        final pending = await messages.pendingFor(peer);
        for (final m in pending) {
          if (!isOpen(peer)) return;
          await sendNow(peer, m);
        }
        for (final op in await messages.pendingOps(peer)) {
          if (!isOpen(peer)) return;
          if (op.type == T.del) {
            sendRaw(peer, T.del, {'id': op.payload}); // removed on del-ack
          } else {
            _pipes[peer]!.sendText(op.payload); // small control envelope
            await messages.removePendingOp(op.id, peer);
          }
        }
        final receipts = await messages.unsyncedReceiptsFor(peer, me);
        if (receipts.isNotEmpty && isOpen(peer)) {
          for (var i = 0; i < receipts.length; i += 200) {
            final part = receipts.sublist(i, math.min(i + 200, receipts.length));
            _pipes[peer]!.sendText(encodeEnvelope(T.read, {'ids': part}));
          }
          await messages.markReceiptsSynced(receipts, me);
        }
      } while (_flushAgain.contains(peer));
    } catch (e) {
      log('engine', 'flush error: $e');
    } finally {
      _flushing.remove(peer);
    }
  }

  /// Sends one outgoing message to one recipient over an open pipe.
  Future<void> sendNow(String peer, Message m) async {
    final pipe = _pipes[peer];
    if (pipe == null || !pipe.isOpen) return;
    if (m.media == null) {
      pipe.sendText(encodeEnvelope(T.msg, {
        'id': m.id,
        'chatId': m.chatId,
        'kind': 'text',
        'body': m.body ?? '',
        if (m.replyToId != null) 'replyTo': m.replyToId,
        if (m.forwarded) 'fwd': true,
        if (m.extra != null) 'x': m.extra,
        'ts': m.createdAt,
      }));
      await messages.markAttempt(m.id, peer);
      return;
    }
    await _offerFile(pipe, m);
  }

  Future<void> sendTyping(String peer, String chatId) async {
    _pipes[peer]?.sendText(encodeEnvelope(T.typing, {'chatId': chatId}));
  }

  /// Sends only queued read receipts (no message re-sends).
  Future<void> sendReadReceipts(String peer) async {
    final pipe = _pipes[peer];
    if (pipe == null || !pipe.isOpen) return;
    final receipts = await messages.unsyncedReceiptsFor(peer, me);
    if (receipts.isEmpty) return;
    for (var i = 0; i < receipts.length; i += 200) {
      pipe.sendText(encodeEnvelope(T.read, {'ids': receipts.sublist(i, math.min(i + 200, receipts.length))}));
    }
    await messages.markReceiptsSynced(receipts, me);
  }

  // ---------------------------------------------------------------------------
  // Outgoing files

  Future<void> _offerFile(DataPipe pipe, Message m) async {
    final media = m.media!;
    final peer = pipe.peerId;
    final path = media.localPath;
    if (path == null || !await File(path).exists()) {
      await transfers.update(m.id, peer, 'out', state: TransferState.failed, error: 'File is not on this phone');
      await messages.markDelivery(m.id, peer, DeliveryState.failed);
      return;
    }
    var t = await transfers.get(m.id, peer, 'out');
    if (t == null) return;
    if (t.state == TransferState.done) {
      // Receiver had it but our ack got lost: re-offer, receiver will re-ack.
    }
    var chunkSize = t.chunkSize;
    if (t.chunksDone == 0) {
      final negotiated = negotiateChunkSize(pipe.maxMessageSize);
      if (negotiated != chunkSize) {
        chunkSize = negotiated;
        await transfers.setChunking(m.id, peer, chunkSize, (media.size / chunkSize).ceil());
        t = (await transfers.get(m.id, peer, 'out'))!;
      }
    }
    pipe.sendText(encodeEnvelope(T.file, {
      'id': m.id,
      'chatId': m.chatId,
      'kind': m.kind.name,
      if (m.body != null && m.body!.isNotEmpty) 'body': m.body,
      if (m.replyToId != null) 'replyTo': m.replyToId,
      if (m.forwarded) 'fwd': true,
      'ts': m.createdAt,
      'name': media.fileName,
      'mime': media.mime,
      'size': media.size,
      'sha256': media.sha256,
      'chunkSize': t.chunkSize,
      'total': t.totalChunks,
      if (media.durationMs != null) 'durationMs': media.durationMs,
    }));
    await messages.markAttempt(m.id, peer);
  }

  Future<void> _onFileReq(String peer, Map<String, dynamic> env) async {
    final id = env['id'];
    final from = env['from'];
    if (!isUuid(id) || from is! int || from < 0) return;
    final m = await messages.get(id as String);
    if (m == null || !m.isOutgoing || m.media == null) return;
    final t = await transfers.get(id, peer, 'out');
    if (t == null || from > t.totalChunks) return;
    final key = _key(peer, id);
    _out.remove(key)?.cancel();
    final s = _OutSession(
      peer: peer,
      messageId: id,
      path: m.media!.localPath!,
      size: m.media!.size,
      chunkSize: t.chunkSize,
      total: t.totalChunks,
      start: from,
    );
    _out[key] = s;
    await transfers.update(id, peer, 'out', state: TransferState.active, chunksDone: from, clearError: true);
    unawaited(_pump(s));
  }

  Future<void> _pump(_OutSession s) async {
    RandomAccessFile? raf;
    try {
      raf = await File(s.path).open();
      while (s.next < s.total && !s.cancelled) {
        final pipe = _pipes[s.peer];
        if (pipe == null || !pipe.isOpen) break;
        if (s.next - s.acked >= AppConfig.chunkWindow) {
          final gotAck = await s.waitForAck(const Duration(seconds: 30));
          if (!gotAck && !s.cancelled) {
            // Stalled: go back to the last acknowledged chunk.
            log('engine', 'transfer ${s.messageId} stalled, rewinding to ${s.acked}');
            s.next = s.acked;
          }
          continue;
        }
        final offset = s.next * s.chunkSize;
        final len = math.min(s.chunkSize, s.size - offset);
        await raf.setPosition(offset);
        final data = await raf.read(len);
        pipe.sendBinary(encodeChunk(s.messageId, s.next, data));
        s.next++;
        // Yield so acks and UI can run.
        if (s.next % 8 == 0) await Future<void>.delayed(Duration.zero);
      }
    } catch (e) {
      log('engine', 'pump error: $e');
      await transfers.update(s.messageId, s.peer, 'out', state: TransferState.failed, error: 'Couldn\'t read file');
      _out.remove(_key(s.peer, s.messageId));
      return;
    } finally {
      await raf?.close();
    }
    if (s.cancelled || !isOpen(s.peer)) {
      await transfers.update(s.messageId, s.peer, 'out', state: TransferState.paused, chunksDone: s.acked);
    }
    // When all chunks are sent we wait for file-done / ack from receiver.
  }

  Future<void> _onFileAck(String peer, Map<String, dynamic> env) async {
    final id = env['id'];
    final upto = env['upto'];
    if (!isUuid(id) || upto is! int) return;
    final s = _out[_key(peer, id as String)];
    if (s == null) return;
    if (upto > s.acked && upto <= s.total) {
      s.acked = upto;
      s.signalAck();
      await transfers.update(id, peer, 'out', chunksDone: upto);
    }
  }

  Future<void> _onFileDone(String peer, Map<String, dynamic> env) async {
    final id = env['id'];
    if (!isUuid(id)) return;
    final ok = env['ok'] == true;
    final key = _key(peer, id as String);
    final s = _out.remove(key);
    s?.cancel();
    final t = await transfers.get(id, peer, 'out');
    if (t == null) return;
    if (ok) {
      await transfers.update(id, peer, 'out', state: TransferState.done, chunksDone: t.totalChunks, clearError: true);
    } else {
      await transfers.update(id, peer, 'out', state: TransferState.failed, error: 'File failed verification on the receiver');
      await messages.markDelivery(id, peer, DeliveryState.failed);
    }
  }

  /// User tapped pause on an outgoing transfer.
  Future<void> pauseOutgoing(String messageId, String peer) async {
    final s = _out.remove(_key(peer, messageId));
    s?.cancel();
    await transfers.update(messageId, peer, 'out', state: TransferState.paused, chunksDone: s?.acked);
  }

  /// User tapped resume / retry on an outgoing transfer.
  Future<void> resumeOutgoing(String messageId, String peer) async {
    await messages.resetFailed(messageId, peer);
    await transfers.update(messageId, peer, 'out', state: TransferState.queued, clearError: true);
    final m = await messages.get(messageId);
    if (m != null && isOpen(peer)) await sendNow(peer, m);
  }

  // ---------------------------------------------------------------------------
  // Incoming

  Future<void> onText(String peer, String text) async {
    final env = decodeEnvelope(text);
    if (env == null) return;
    try {
      switch (env['t']) {
        case T.msg:
          await _onMsg(peer, env);
        case T.ack:
          if (isUuid(env['id']) && env['state'] == 'delivered') {
            await messages.markDelivery(env['id'] as String, peer, DeliveryState.delivered);
          }
        case T.read:
          final ids = env['ids'];
          if (ids is List && ids.length <= 500) {
            for (final id in ids) {
              if (isUuid(id)) await messages.markDelivery(id as String, peer, DeliveryState.read);
            }
          }
        case T.typing:
          final chatId = env['chatId'];
          if (chatId is String && await authorize(chatId, peer)) _typing.add(TypingEvent(chatId, peer));
        case T.file:
          await _onFileOffer(peer, env);
        case T.fileReq:
          await _onFileReq(peer, env);
        case T.fileAck:
          await _onFileAck(peer, env);
        case T.fileDone:
          await _onFileDone(peer, env);
        case T.del:
          final id = env['id'];
          if (!isUuid(id)) return;
          final m = await messages.get(id as String);
          if (m != null && !m.isOutgoing && m.senderId == peer) {
            final path = await messages.markDeleted(id);
            await store.deleteIfExists(path);
            final key = _key(peer, id);
            final s = _in.remove(key);
            if (s != null) {
              await s.close();
              await store.deleteIfExists(store.partPath(id));
            }
          }
          sendRaw(peer, T.delAck, {'id': id});
        case T.delAck:
          final id = env['id'];
          if (isUuid(id)) await messages.removePendingOp(id as String, peer);
        default:
          await onCustom?.call(peer, env);
      }
    } catch (e) {
      log('engine', 'onText error ${env['t']}: $e');
    }
  }

  void _ack(String peer, String id) {
    _pipes[peer]?.sendText(encodeEnvelope(T.ack, {'id': id, 'state': 'delivered'}));
  }

  int _sanitizeTs(Object? ts) {
    final now = nowMs();
    if (ts is! int || ts <= 0 || ts > now + 5 * 60 * 1000) return now;
    return ts;
  }

  Future<void> _onMsg(String peer, Map<String, dynamic> env) async {
    final id = env['id'];
    final chatId = env['chatId'];
    final body = env['body'];
    if (!isUuid(id) || chatId is! String || body is! String || body.length > 65536) return;
    if (env['kind'] != 'text') return;
    if (!await authorize(chatId, peer)) {
      log('engine', 'rejected message for unauthorized chat');
      return;
    }
    final replyTo = env['replyTo'];
    final m = Message(
      id: id as String,
      chatId: chatId,
      senderId: peer,
      kind: MessageKind.text,
      body: body,
      replyToId: isUuid(replyTo) ? replyTo as String : null,
      createdAt: _sanitizeTs(env['ts']),
      isOutgoing: false,
      status: 'received',
      forwarded: env['fwd'] == true,
      extra: _safeExtra(env['x']),
    );
    final inserted = await messages.insertIncoming(m, chatOpen: isChatOpen?.call(chatId) ?? false);
    if (inserted) _incoming.add(IncomingEvent(m));
    _ack(peer, id); // always ack, duplicates included
  }

  /// Only known, small event payloads are accepted from friends.
  static Map<String, dynamic>? _safeExtra(Object? x) {
    if (x is! Map<String, dynamic>) return null;
    final type = x['type'];
    if (type != 'calllink' && type != 'schedule') return null;
    try {
      if (jsonEncode(x).length > 1024) return null;
    } catch (_) {
      return null;
    }
    return x;
  }

  static const _mediaKinds = {'image', 'video', 'voice', 'audio', 'document'};

  Future<void> _onFileOffer(String peer, Map<String, dynamic> env) async {
    final id = env['id'];
    final chatId = env['chatId'];
    final kindName = env['kind'];
    final name = env['name'];
    final mime = env['mime'];
    final size = env['size'];
    final sha = env['sha256'];
    final chunkSize = env['chunkSize'];
    final total = env['total'];
    if (!isUuid(id) || chatId is! String || kindName is! String || !_mediaKinds.contains(kindName)) return;
    if (name is! String || mime is! String || mime.length > 100 || !isSha256Hex(sha)) return;
    if (size is! int || size <= 0 || chunkSize is! int || chunkSize < 1024 || chunkSize > AppConfig.maxChunkSize) return;
    if (total is! int || total != (size / chunkSize).ceil()) return;
    final kind = kindFromName(kindName);
    if (size > (limits[limitKeyFor(kind)] ?? 0)) return;
    final caption = env['body'];
    if (caption != null && (caption is! String || caption.length > 4096)) return;
    if (!await authorize(chatId, peer)) return;

    final existing = await messages.get(id as String);
    if (existing != null && existing.senderId != peer) return; // id collision / spoof
    if (existing?.media?.complete == true) {
      _pipes[peer]?.sendText(encodeEnvelope(T.fileDone, {'id': id, 'ok': true}));
      _ack(peer, id);
      return;
    }
    if (existing == null) {
      final replyTo = env['replyTo'];
      final durationMs = env['durationMs'];
      final m = Message(
        id: id,
        chatId: chatId,
        senderId: peer,
        kind: kind,
        body: caption as String?,
        replyToId: isUuid(replyTo) ? replyTo as String : null,
        createdAt: _sanitizeTs(env['ts']),
        isOutgoing: false,
        status: 'received',
        forwarded: env['fwd'] == true,
      );
      final media = MediaInfo(
        messageId: id,
        fileName: sanitizeFileName(name),
        mime: mime,
        size: size,
        sha256: sha as String,
        localPath: null,
        complete: false,
        durationMs: durationMs is int ? durationMs : null,
      );
      final inserted = await messages.insertIncoming(m, media: media, chatOpen: isChatOpen?.call(chatId) ?? false);
      if (inserted) _incoming.add(IncomingEvent(m));
    }
    var t = await transfers.ensureIncoming(
      messageId: id,
      peerId: peer,
      totalChunks: total,
      chunkSize: chunkSize,
      bytesTotal: size,
    );
    if (t.chunkSize != chunkSize || t.totalChunks != total) {
      await transfers.setChunking(id, peer, chunkSize, total, direction: 'in');
      await store.deleteIfExists(store.partPath(id));
      t = (await transfers.get(id, peer, 'in'))!;
    }
    await _startReceive(peer, id, t);
  }

  /// User tapped retry on a failed/paused incoming file.
  Future<void> retryIncoming(String messageId, String peer) async {
    final t = await transfers.get(messageId, peer, 'in');
    if (t == null || !isOpen(peer)) return;
    await transfers.update(messageId, peer, 'in', state: TransferState.queued, clearError: true);
    await _startReceive(peer, messageId, (await transfers.get(messageId, peer, 'in'))!);
  }

  Future<void> _startReceive(String peer, String id, Transfer t) async {
    final key = _key(peer, id);
    if (_in.containsKey(key)) return; // already receiving
    final media = await messages.media(id);
    if (media == null) return;

    // Storage check (needs the remaining bytes plus a safety margin).
    final free = await store.freeBytes();
    final remaining = media.size - t.bytesDone;
    if (free != null && free - remaining < AppConfig.minFreeSpaceBytes) {
      await transfers.update(id, peer, 'in', state: TransferState.failed, error: 'Not enough storage on phone');
      return;
    }

    final part = File(store.partPath(id));
    final onDisk = await part.exists() ? await part.length() : 0;
    var from = math.min(t.chunksDone, onDisk ~/ t.chunkSize);
    if (onDisk == media.size && t.chunksDone >= t.totalChunks) from = t.totalChunks;
    final raf = await part.open(mode: FileMode.append);
    if (from < t.totalChunks) {
      await raf.truncate(from * t.chunkSize);
      await raf.setPosition(from * t.chunkSize);
    }
    await messages.setMediaLocal(id, path: part.path, complete: false);
    final s = _InSession(
      peer: peer,
      messageId: id,
      raf: raf,
      written: from,
      total: t.totalChunks,
      chunkSize: t.chunkSize,
      size: media.size,
      sha256: media.sha256,
      kind: (await messages.get(id))!.kind,
      fileName: media.fileName,
      attempts: t.attempts,
    );
    _in[key] = s;
    if (from >= t.totalChunks) {
      await _finishReceive(s);
      return;
    }
    await transfers.update(id, peer, 'in', state: TransferState.active, chunksDone: from, clearError: true);
    _pipes[peer]?.sendText(encodeEnvelope(T.fileReq, {'id': id, 'from': from}));
  }

  Future<void> onBinary(String peer, Uint8List bytes) async {
    final f = decodeChunk(bytes);
    if (f == null) return;
    final s = _in[_key(peer, f.messageId)];
    if (s == null || s.finishing) return;
    if (f.index != s.expected) {
      if (f.index > s.expected && !s.resyncRequested) {
        s.resyncRequested = true;
        _pipes[peer]?.sendText(encodeEnvelope(T.fileReq, {'id': s.messageId, 'from': s.expected}));
      }
      return; // duplicate or out of order: ignore
    }
    final expectedLen = f.index == s.total - 1 ? s.size - s.chunkSize * (s.total - 1) : s.chunkSize;
    if (f.payload.length != expectedLen) {
      log('engine', 'bad chunk length');
      return;
    }
    s.expected++;
    s.resyncRequested = false;
    // Serialise disk writes per session.
    final payload = Uint8List.fromList(f.payload);
    s.queue = s.queue.then((_) async {
      if (s.closed) return;
      await s.raf.writeFrom(payload);
      s.written++;
      if (s.written % AppConfig.ackEvery == 0 || s.written == s.total) {
        _pipes[peer]?.sendText(encodeEnvelope(T.fileAck, {'id': s.messageId, 'upto': s.written}));
        await transfers.update(s.messageId, peer, 'in', chunksDone: s.written);
      }
      if (s.written == s.total) await _finishReceive(s);
    }).catchError((Object e) async {
      log('engine', 'write error: $e');
      await s.close();
      _in.remove(_key(peer, s.messageId));
      await transfers.update(s.messageId, peer, 'in', state: TransferState.failed, error: 'Couldn\'t save file (storage?)');
    });
  }

  Future<void> _finishReceive(_InSession s) async {
    s.finishing = true;
    await s.close();
    final key = _key(s.peer, s.messageId);
    final partPath = store.partPath(s.messageId);
    final actual = await MediaStore.sha256OfFile(partPath);
    if (actual == s.sha256) {
      final dest = store.finalPath(s.kind, s.messageId, s.fileName);
      await File(partPath).rename(dest);
      await messages.setMediaLocal(s.messageId, path: dest, complete: true);
      await transfers.update(s.messageId, s.peer, 'in', state: TransferState.done, chunksDone: s.total, clearError: true);
      _in.remove(key);
      _pipes[s.peer]?.sendText(encodeEnvelope(T.fileDone, {'id': s.messageId, 'ok': true}));
      _ack(s.peer, s.messageId);
      return;
    }
    // Integrity failure: start over (bounded).
    log('engine', 'sha256 mismatch for ${s.messageId}');
    await store.deleteIfExists(partPath);
    _in.remove(key);
    if (s.attempts + 1 >= 3) {
      await transfers.update(s.messageId, s.peer, 'in',
          state: TransferState.failed, chunksDone: 0, error: 'File arrived corrupted (hash mismatch)', bumpAttempts: true);
      _pipes[s.peer]?.sendText(encodeEnvelope(T.fileDone, {'id': s.messageId, 'ok': false}));
      return;
    }
    await transfers.update(s.messageId, s.peer, 'in', state: TransferState.queued, chunksDone: 0, bumpAttempts: true);
    final t = await transfers.get(s.messageId, s.peer, 'in');
    if (t != null) await _startReceive(s.peer, s.messageId, t);
  }

  Future<void> dispose() async {
    for (final p in _pipes.keys.toList()) {
      await detach(p);
    }
    await _typing.close();
    await _incoming.close();
  }
}

class _OutSession {
  _OutSession({
    required this.peer,
    required this.messageId,
    required this.path,
    required this.size,
    required this.chunkSize,
    required this.total,
    required int start,
  })  : next = start,
        acked = start;

  final String peer;
  final String messageId;
  final String path;
  final int size;
  final int chunkSize;
  final int total;
  int next;
  int acked;
  bool cancelled = false;
  Completer<void>? _waiter;

  Future<bool> waitForAck(Duration timeout) async {
    final c = _waiter = Completer<void>();
    try {
      await c.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  void signalAck() {
    final w = _waiter;
    if (w != null && !w.isCompleted) w.complete();
  }

  void cancel() {
    cancelled = true;
    signalAck();
  }
}

class _InSession {
  _InSession({
    required this.peer,
    required this.messageId,
    required this.raf,
    required this.written,
    required this.total,
    required this.chunkSize,
    required this.size,
    required this.sha256,
    required this.kind,
    required this.fileName,
    required this.attempts,
  }) : expected = written;

  final String peer;
  final String messageId;
  final RandomAccessFile raf;
  int written;
  int expected;
  final int total;
  final int chunkSize;
  final int size;
  final String sha256;
  final MessageKind kind;
  final String fileName;
  final int attempts;
  bool closed = false;
  bool finishing = false;
  bool resyncRequested = false;
  Future<void> queue = Future.value();

  Future<void> close() async {
    if (closed) return;
    closed = true;
    try {
      await raf.close();
    } catch (_) {}
  }
}
