import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../db/app_database.dart';
import '../models/models.dart';

class MessageRepository {
  MessageRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  /// Saves an outgoing message FIRST (before any network), with one
  /// delivery_status row per recipient and, for media, one outgoing transfer
  /// row per recipient. Everything in one transaction.
  Future<void> createOutgoing({
    required Message message,
    required List<String> recipients,
    MediaInfo? media,
    int chunkSize = 0,
  }) async {
    final now = nowMs();
    await _db.transaction((txn) async {
      await txn.insert('messages', message.toRow());
      if (media != null) await txn.insert('media', media.toRow());
      for (final r in recipients) {
        await txn.insert('delivery_status', {
          'message_id': message.id,
          'recipient_id': r,
          'state': DeliveryState.pending.name,
          'updated_at': now,
        });
        if (media != null) {
          await txn.insert('transfer_queue', {
            'message_id': message.id,
            'peer_id': r,
            'direction': 'out',
            'state': TransferState.queued.name,
            'chunks_done': 0,
            'total_chunks': (media.size / chunkSize).ceil(),
            'chunk_size': chunkSize,
            'bytes_total': media.size,
            'updated_at': now,
          });
        }
      }
      await txn.update('chats', {'last_message_at': message.createdAt, 'hidden': 0},
          where: 'id = ?', whereArgs: [message.chatId]);
    });
    _adb.notify('messages');
  }

  /// Inserts an incoming message exactly once. Returns false if a message
  /// with the same id already exists (duplicate from a retry/reconnect).
  Future<bool> insertIncoming(Message message, {MediaInfo? media, bool chatOpen = false}) async {
    final inserted = await _db.transaction((txn) async {
      final exists = await txn.query('messages', columns: ['id'], where: 'id = ?', whereArgs: [message.id], limit: 1);
      if (exists.isNotEmpty) return false;
      final row = message.toRow()..['received_at'] = nowMs();
      await txn.insert('messages', row);
      if (media != null) await txn.insert('media', media.toRow());
      await txn.rawUpdate(
        'UPDATE chats SET last_message_at = MAX(last_message_at, ?), unread = unread + ?, hidden = 0 WHERE id = ?',
        [message.createdAt, chatOpen ? 0 : 1, message.chatId],
      );
      return true;
    });
    if (inserted) _adb.notify('messages');
    return inserted;
  }

  Future<Message?> get(String id) async {
    final rows = await _db.query('messages', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return Message.fromRow(rows.first, media: await media(id));
  }

  Future<MediaInfo?> media(String messageId) async {
    final rows = await _db.query('media', where: 'message_id = ?', whereArgs: [messageId], limit: 1);
    return rows.isEmpty ? null : MediaInfo.fromRow(rows.first);
  }

  Future<void> setMediaLocal(String messageId, {required String path, required bool complete}) async {
    await _db.update('media', {'local_path': path, 'complete': complete ? 1 : 0},
        where: 'message_id = ?', whereArgs: [messageId]);
    _adb.notify('messages');
  }

  Future<List<Message>> listForChat(String chatId, {int limit = 300}) async {
    final rows = await _db.rawQuery('''
      SELECT m.*,
        (SELECT COUNT(*) FROM delivery_status d WHERE d.message_id = m.id) AS recipient_count,
        (SELECT COUNT(*) FROM delivery_status d WHERE d.message_id = m.id AND d.state IN ('delivered','read')) AS delivered_count
      FROM messages m WHERE m.chat_id = ?
      ORDER BY m.created_at DESC LIMIT ?
    ''', [chatId, limit]);
    final ids = rows.map((r) => r['id'] as String).toList();
    final mediaById = <String, MediaInfo>{};
    final transferById = <String, Transfer>{};
    if (ids.isNotEmpty) {
      final qs = List.filled(ids.length, '?').join(',');
      for (final r in await _db.rawQuery('SELECT * FROM media WHERE message_id IN ($qs)', ids)) {
        mediaById[r['message_id'] as String] = MediaInfo.fromRow(r);
      }
      // Most relevant transfer row per message: active > queued/paused > failed > done.
      final trows = await _db.rawQuery('''
        SELECT * FROM transfer_queue WHERE message_id IN ($qs)
        ORDER BY CASE state WHEN 'active' THEN 0 WHEN 'paused' THEN 1 WHEN 'queued' THEN 2
                 WHEN 'failed' THEN 3 ELSE 4 END
      ''', ids);
      for (final r in trows) {
        transferById.putIfAbsent(r['message_id'] as String, () => Transfer.fromRow(r));
      }
    }
    return rows
        .map((r) => Message.fromRow(r, media: mediaById[r['id']], transfer: transferById[r['id']]))
        .toList()
        .reversed
        .toList();
  }

  Stream<List<Message>> watchChat(String chatId) async* {
    yield await listForChat(chatId);
    await for (final t in _adb.changes) {
      if (t == 'messages' || t == 'transfers' || t == 'users') yield await listForChat(chatId);
    }
  }

  /// Outgoing messages that [peerId] has not acknowledged yet, oldest first.
  Future<List<Message>> pendingFor(String peerId) async {
    final rows = await _db.rawQuery('''
      SELECT m.* FROM messages m
      JOIN delivery_status d ON d.message_id = m.id
      WHERE d.recipient_id = ? AND d.state IN ('pending','sent') AND m.is_outgoing = 1 AND m.deleted = 0
      ORDER BY m.created_at ASC
    ''', [peerId]);
    final out = <Message>[];
    for (final r in rows) {
      out.add(Message.fromRow(r, media: await media(r['id'] as String)));
    }
    return out;
  }

  Future<Set<String>> peersWithPending() async {
    final rows = await _db.rawQuery(
        "SELECT DISTINCT recipient_id FROM delivery_status WHERE state IN ('pending','sent')");
    return rows.map((r) => r['recipient_id'] as String).toSet();
  }

  Future<void> markAttempt(String messageId, String recipient) async {
    await _db.rawUpdate(
      "UPDATE delivery_status SET attempts = attempts + 1, last_attempt_at = ?, "
      "state = CASE WHEN state = 'pending' THEN 'sent' ELSE state END "
      'WHERE message_id = ? AND recipient_id = ?',
      [nowMs(), messageId, recipient],
    );
    await _recompute(messageId);
  }

  /// Moves a recipient's state forward only (pending < sent < delivered < read).
  /// Returns false if the ack was unknown (not our message / not that peer).
  Future<bool> markDelivery(String messageId, String recipient, DeliveryState state) async {
    final rows = await _db.query('delivery_status',
        where: 'message_id = ? AND recipient_id = ?', whereArgs: [messageId, recipient], limit: 1);
    if (rows.isEmpty) return false;
    final current = deliveryFromName(rows.first['state'] as String);
    final rank = {DeliveryState.pending: 0, DeliveryState.failed: 0, DeliveryState.sent: 1, DeliveryState.delivered: 2, DeliveryState.read: 3};
    if (rank[state]! <= rank[current]! && state != DeliveryState.failed) return true;
    if (state == DeliveryState.failed && rank[current]! >= 2) return true;
    await _db.update('delivery_status', {'state': state.name, 'updated_at': nowMs()},
        where: 'message_id = ? AND recipient_id = ?', whereArgs: [messageId, recipient]);
    await _recompute(messageId);
    return true;
  }

  /// User asked to retry: failed -> pending.
  Future<void> resetFailed(String messageId, String recipient) async {
    await _db.update('delivery_status', {'state': DeliveryState.pending.name, 'updated_at': nowMs()},
        where: "message_id = ? AND recipient_id = ? AND state = 'failed'", whereArgs: [messageId, recipient]);
    await _recompute(messageId);
  }

  Future<void> _recompute(String messageId) async {
    final rows = await _db.query('delivery_status', columns: ['state'], where: 'message_id = ?', whereArgs: [messageId]);
    if (rows.isEmpty) return;
    final states = rows.map((r) => deliveryFromName(r['state'] as String)).toList();
    String agg;
    if (states.every((s) => s == DeliveryState.read)) {
      agg = 'read';
    } else if (states.every((s) => s == DeliveryState.read || s == DeliveryState.delivered)) {
      agg = 'delivered';
    } else if (states.any((s) => s == DeliveryState.failed)) {
      agg = 'failed';
    } else if (states.any((s) => s != DeliveryState.pending)) {
      agg = 'sent';
    } else {
      agg = 'pending';
    }
    await _db.update('messages', {'status': agg}, where: 'id = ?', whereArgs: [messageId]);
    _adb.notify('messages');
  }

  /// Crash recovery: anything we handed to a channel but never got an ack
  /// for is unknown -> resend (the receiver de-duplicates by message id).
  Future<void> recoverAfterRestart() async {
    await _db.rawUpdate("UPDATE delivery_status SET state = 'pending' WHERE state = 'sent'");
    _adb.notify('messages');
  }

  /// Marks every incoming message of a chat as read and queues read receipts.
  Future<int> markChatRead(String chatId, String me, {required bool sendReceipts}) async {
    final now = nowMs();
    final n = await _db.transaction((txn) async {
      final rows = await txn.query('messages',
          columns: ['id'], where: "chat_id = ? AND is_outgoing = 0 AND status != 'read'", whereArgs: [chatId]);
      if (rows.isEmpty) return 0;
      await txn.rawUpdate("UPDATE messages SET status = 'read' WHERE chat_id = ? AND is_outgoing = 0", [chatId]);
      if (sendReceipts) {
        for (final r in rows) {
          await txn.insert('read_receipts', {'message_id': r['id'], 'reader_id': me, 'read_at': now, 'synced': 0},
              conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }
      return rows.length;
    });
    if (n > 0) _adb.notify('messages');
    return n;
  }

  /// Read receipts that still need to be sent to [senderId].
  Future<List<String>> unsyncedReceiptsFor(String senderId, String me) async {
    final rows = await _db.rawQuery('''
      SELECT r.message_id FROM read_receipts r
      JOIN messages m ON m.id = r.message_id
      WHERE r.synced = 0 AND r.reader_id = ? AND m.sender_id = ?
    ''', [me, senderId]);
    return rows.map((r) => r['message_id'] as String).toList();
  }

  Future<void> markReceiptsSynced(List<String> ids, String me) async {
    if (ids.isEmpty) return;
    final qs = List.filled(ids.length, '?').join(',');
    await _db.rawUpdate('UPDATE read_receipts SET synced = 1 WHERE reader_id = ? AND message_id IN ($qs)', [me, ...ids]);
  }

  /// "Delete for everyone": wipes text and local media, keeps a tombstone row.
  Future<String?> markDeleted(String messageId) async {
    final media = await this.media(messageId);
    await _db.transaction((txn) async {
      await txn.update('messages', {'deleted': 1, 'body': null}, where: 'id = ?', whereArgs: [messageId]);
      await txn.delete('media', where: 'message_id = ?', whereArgs: [messageId]);
      await txn.delete('transfer_queue', where: 'message_id = ?', whereArgs: [messageId]);
    });
    _adb.notify('messages');
    return media?.localPath;
  }

  Future<void> addPendingOp(String id, String peer, String type, String payload) async {
    await _db.insert('pending_ops', {'id': id, 'peer_id': peer, 'type': type, 'payload': payload, 'created_at': nowMs()},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<({String id, String type, String payload})>> pendingOps(String peer) async {
    final rows = await _db.query('pending_ops', where: 'peer_id = ?', whereArgs: [peer], orderBy: 'created_at');
    return rows.map((r) => (id: r['id'] as String, type: r['type'] as String, payload: r['payload'] as String)).toList();
  }

  Future<void> removePendingOp(String id, String peer) async {
    await _db.delete('pending_ops', where: 'id = ? AND peer_id = ?', whereArgs: [id, peer]);
  }

  Future<Set<String>> peersWithPendingOps() async {
    final rows = await _db.rawQuery('SELECT DISTINCT peer_id FROM pending_ops');
    return rows.map((r) => r['peer_id'] as String).toSet();
  }

  Future<void> deleteLocal(String messageId) async {
    await _db.delete('messages', where: 'id = ?', whereArgs: [messageId]);
    _adb.notify('messages');
  }

  /// Sender-side media whose every recipient has acknowledged delivery
  /// before [olderThanMs]. Used by the retention policy.
  Future<List<MediaInfo>> deliveredOutgoingMediaBefore(int olderThanMs) async {
    final rows = await _db.rawQuery('''
      SELECT md.* FROM media md JOIN messages m ON m.id = md.message_id
      WHERE m.is_outgoing = 1 AND md.local_path IS NOT NULL AND m.created_at < ?
        AND NOT EXISTS (SELECT 1 FROM delivery_status d WHERE d.message_id = m.id
                        AND d.state NOT IN ('delivered','read'))
    ''', [olderThanMs]);
    return rows.map(MediaInfo.fromRow).toList();
  }

  Future<void> clearMediaPath(String messageId) async {
    await _db.update('media', {'local_path': null}, where: 'message_id = ?', whereArgs: [messageId]);
    _adb.notify('messages');
  }

  /// Call history lines (system messages) with the chat title.
  Future<List<({Message message, String title, String? peerId})>> callLog({int limit = 100}) async {
    final rows = await _db.rawQuery('''
      SELECT m.*, c.title AS chat_title, c.peer_id AS chat_peer FROM messages m
      JOIN chats c ON c.id = m.chat_id
      WHERE m.kind = 'system' AND c.type = 'dm' AND m.sender_id != 'system'
      ORDER BY m.created_at DESC LIMIT ?
    ''', [limit]);
    return rows
        .map((r) => (message: Message.fromRow(r), title: r['chat_title'] as String, peerId: r['chat_peer'] as String?))
        .toList();
  }

  Stream<List<({Message message, String title, String? peerId})>> watchCallLog() async* {
    yield await callLog();
    await for (final t in _adb.changes) {
      if (t == 'messages') yield await callLog();
    }
  }

  /// Bytes per kind of completed local media.
  Future<Map<String, int>> usageByKind() async {
    final rows = await _db.rawQuery('''
      SELECT m.kind AS kind, SUM(md.size) AS total FROM media md
      JOIN messages m ON m.id = md.message_id
      WHERE md.local_path IS NOT NULL AND md.complete = 1
      GROUP BY m.kind
    ''');
    return {for (final r in rows) r['kind'] as String: (r['total'] as int?) ?? 0};
  }
  // ---------------------------------------------------------------------------
  // v8: star, reactions, search, clear, disappearing, export

  Future<void> setStarred(List<String> ids, bool starred) async {
    if (ids.isEmpty) return;
    final qs = List.filled(ids.length, '?').join(',');
    await _db.rawUpdate('UPDATE messages SET starred = ? WHERE id IN ($qs)', [starred ? 1 : 0, ...ids]);
    _adb.notify('messages');
  }

  /// Sets (or removes, with an empty [emoji]) [userId]'s reaction.
  Future<bool> setReaction(String messageId, String userId, String emoji) async {
    final rows = await _db.query('messages', columns: ['reactions'], where: 'id = ?', whereArgs: [messageId], limit: 1);
    if (rows.isEmpty) return false;
    final current = <String, String>{};
    final raw = rows.first['reactions'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final v = jsonDecode(raw);
        if (v is Map) v.forEach((k, e) => current[k.toString()] = e.toString());
      } catch (_) {}
    }
    if (emoji.isEmpty) {
      current.remove(userId);
    } else {
      current[userId] = emoji;
    }
    await _db.update('messages', {'reactions': current.isEmpty ? null : jsonEncode(current)},
        where: 'id = ?', whereArgs: [messageId]);
    _adb.notify('messages');
    return true;
  }

  Future<List<Message>> search(String chatId, String query, {int limit = 200}) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final rows = await _db.rawQuery(
      'SELECT * FROM messages WHERE chat_id = ? AND deleted = 0 AND instr(lower(body), ?) > 0 '
      'ORDER BY created_at DESC LIMIT ?',
      [chatId, q, limit],
    );
    return rows.map((r) => Message.fromRow(r)).toList();
  }

  Future<List<Message>> starred() async {
    final rows = await _db.rawQuery('SELECT * FROM messages WHERE starred = 1 ORDER BY created_at DESC LIMIT 500');
    final out = <Message>[];
    for (final r in rows) {
      out.add(Message.fromRow(r, media: await media(r['id'] as String)));
    }
    return out;
  }

  Stream<List<Message>> watchStarred() async* {
    yield await starred();
    await for (final t in _adb.changes) {
      if (t == 'messages') yield await starred();
    }
  }

  /// Deletes this chat's messages on this phone. Returns local media paths
  /// to remove from storage.
  Future<List<String>> clearChat(String chatId, {bool keepStarred = false}) async {
    final starredCond = keepStarred ? ' AND m.starred = 0' : '';
    final paths = await _db.rawQuery(
      'SELECT md.local_path FROM media md JOIN messages m ON m.id = md.message_id '
      'WHERE m.chat_id = ?$starredCond AND md.local_path IS NOT NULL',
      [chatId],
    );
    await _db.transaction((txn) async {
      await txn.delete('messages', where: keepStarred ? 'chat_id = ? AND starred = 0' : 'chat_id = ?', whereArgs: [chatId]);
      await txn.update('chats', {'unread': 0}, where: 'id = ?', whereArgs: [chatId]);
    });
    _adb.notify('messages');
    _adb.notify('chats');
    return paths.map((r) => r['local_path'] as String).toList();
  }

  /// Disappearing messages: deletes messages older than [before] (starred
  /// messages are kept, like WhatsApp). Returns media paths to delete.
  Future<List<String>> deleteOlderThan(String chatId, int before) async {
    final paths = await _db.rawQuery(
      'SELECT md.local_path FROM media md JOIN messages m ON m.id = md.message_id '
      "WHERE m.chat_id = ? AND m.created_at < ? AND m.starred = 0 AND m.kind != 'system' AND md.local_path IS NOT NULL",
      [chatId, before],
    );
    final n = await _db.delete('messages',
        where: "chat_id = ? AND created_at < ? AND starred = 0 AND kind != 'system'", whereArgs: [chatId, before]);
    if (n > 0) _adb.notify('messages');
    return paths.map((r) => r['local_path'] as String).toList();
  }

  /// Every message of a chat, oldest first (for "Export chat").
  Future<List<Message>> allForChat(String chatId) async {
    final rows = await _db.rawQuery('SELECT * FROM messages WHERE chat_id = ? ORDER BY created_at ASC', [chatId]);
    final out = <Message>[];
    for (final r in rows) {
      out.add(Message.fromRow(r, media: await media(r['id'] as String)));
    }
    return out;
  }

  /// Adds a local system line (e.g. "Disappearing messages turned on").
  Future<void> addSystem(String chatId, String text, {String senderId = 'system'}) async {
    await _db.insert('messages', {
      'id': newId(),
      'chat_id': chatId,
      'sender_id': senderId,
      'kind': 'system',
      'body': text,
      'created_at': nowMs(),
      'received_at': nowMs(),
      'is_outgoing': 0,
      'status': 'read',
    });
    _adb.notify('messages');
  }
}
