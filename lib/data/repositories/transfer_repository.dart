import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../db/app_database.dart';
import '../models/models.dart';

class TransferRepository {
  TransferRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  Future<Transfer?> get(String messageId, String peerId, String direction) async {
    final rows = await _db.query('transfer_queue',
        where: 'message_id = ? AND peer_id = ? AND direction = ?',
        whereArgs: [messageId, peerId, direction],
        limit: 1);
    return rows.isEmpty ? null : Transfer.fromRow(rows.first);
  }

  /// Creates the incoming transfer row once; keeps progress if it exists.
  Future<Transfer> ensureIncoming({
    required String messageId,
    required String peerId,
    required int totalChunks,
    required int chunkSize,
    required int bytesTotal,
  }) async {
    await _db.insert(
      'transfer_queue',
      {
        'message_id': messageId,
        'peer_id': peerId,
        'direction': 'in',
        'state': TransferState.queued.name,
        'chunks_done': 0,
        'total_chunks': totalChunks,
        'chunk_size': chunkSize,
        'bytes_total': bytesTotal,
        'updated_at': nowMs(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    _adb.notify('transfers');
    return (await get(messageId, peerId, 'in'))!;
  }

  Future<void> update(
    String messageId,
    String peerId,
    String direction, {
    TransferState? state,
    int? chunksDone,
    String? error,
    bool clearError = false,
    bool bumpAttempts = false,
  }) async {
    final values = <String, Object?>{'updated_at': nowMs()};
    if (state != null) values['state'] = state.name;
    if (chunksDone != null) values['chunks_done'] = chunksDone;
    if (error != null) values['error'] = error;
    if (clearError) values['error'] = null;
    await _db.update('transfer_queue', values,
        where: 'message_id = ? AND peer_id = ? AND direction = ?', whereArgs: [messageId, peerId, direction]);
    if (bumpAttempts) {
      await _db.rawUpdate(
          'UPDATE transfer_queue SET attempts = attempts + 1 WHERE message_id = ? AND peer_id = ? AND direction = ?',
          [messageId, peerId, direction]);
    }
    _adb.notify('transfers');
  }

  /// Changes chunk size before any chunk was transferred (negotiation).
  Future<void> setChunking(String messageId, String peerId, int chunkSize, int totalChunks,
      {String direction = 'out'}) async {
    await _db.update(
      'transfer_queue',
      {'chunk_size': chunkSize, 'total_chunks': totalChunks, 'chunks_done': 0, 'updated_at': nowMs()},
      where: 'message_id = ? AND peer_id = ? AND direction = ?',
      whereArgs: [messageId, peerId, direction],
    );
    _adb.notify('transfers');
  }

  /// Crash recovery: an 'active' transfer after a restart is really paused.
  Future<void> recoverAfterRestart() async {
    await _db.rawUpdate("UPDATE transfer_queue SET state = 'paused' WHERE state = 'active'");
    _adb.notify('transfers');
  }

  /// Outgoing transfers to [peerId] that should be (re)started.
  Future<List<Transfer>> resumableOutgoing(String peerId) async {
    final rows = await _db.query('transfer_queue',
        where: "peer_id = ? AND direction = 'out' AND state IN ('queued','paused','active')",
        whereArgs: [peerId],
        orderBy: 'updated_at ASC');
    return rows.map(Transfer.fromRow).toList();
  }

  Future<List<Transfer>> listOpen() async {
    final rows = await _db.rawQuery('''
      SELECT t.*, md.file_name AS file_name FROM transfer_queue t
      LEFT JOIN media md ON md.message_id = t.message_id
      WHERE t.state != 'done'
      ORDER BY CASE t.state WHEN 'active' THEN 0 WHEN 'failed' THEN 1 ELSE 2 END, t.updated_at DESC
    ''');
    return rows.map(Transfer.fromRow).toList();
  }

  Stream<List<Transfer>> watchOpen() async* {
    yield await listOpen();
    await for (final t in _adb.changes) {
      if (t == 'transfers') yield await listOpen();
    }
  }
}
