import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../db/app_database.dart';
import '../models/models.dart';

class ChatRepository {
  ChatRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  Future<String> ensureDm({required String me, required String peer, required String title}) async {
    final id = dmChatId(me, peer);
    await _db.transaction((txn) async {
      await txn.insert(
        'chats',
        {'id': id, 'type': 'dm', 'title': title, 'peer_id': peer, 'created_at': nowMs()},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await txn.update('chats', {'title': title}, where: 'id = ?', whereArgs: [id]);
      for (final u in [me, peer]) {
        await txn.insert('chat_members', {'chat_id': id, 'user_id': u},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
    _adb.notify('chats');
    return id;
  }

  Future<String> upsertGroup({required String groupId, required String name, required List<String> members}) async {
    final id = groupChatId(groupId);
    await _db.transaction((txn) async {
      await txn.insert(
        'chats',
        {'id': id, 'type': 'group', 'title': name, 'created_at': nowMs()},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await txn.update('chats', {'title': name}, where: 'id = ?', whereArgs: [id]);
      await txn.delete('chat_members', where: 'chat_id = ?', whereArgs: [id]);
      for (final u in members.toSet()) {
        await txn.insert('chat_members', {'chat_id': id, 'user_id': u});
      }
    });
    _adb.notify('chats');
    return id;
  }

  Future<Chat?> get(String chatId) async {
    final rows = await _db.rawQuery('''
      SELECT c.*, COALESCE(pdc.name, c.title) AS display_title, pu.photo_path AS peer_photo FROM chats c
      LEFT JOIN users pu ON pu.id = c.peer_id
      LEFT JOIN device_contacts pdc ON pdc.phone = pu.phone
      WHERE c.id = ? LIMIT 1
    ''', [chatId]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    return Chat(
      id: r['id'] as String,
      type: r['type'] as String,
      title: r['display_title'] as String,
      photoPath: r['peer_photo'] as String?,
      peerId: r['peer_id'] as String?,
      lastMessageAt: r['last_message_at'] as int,
      unread: r['unread'] as int,
    );
  }

  Future<List<String>> members(String chatId) async {
    final rows = await _db.query('chat_members', columns: ['user_id'], where: 'chat_id = ?', whereArgs: [chatId]);
    return rows.map((r) => r['user_id'] as String).toList();
  }

  Future<void> removeMemberLocal(String chatId, String userId) async {
    await _db.delete('chat_members', where: 'chat_id = ? AND user_id = ?', whereArgs: [chatId, userId]);
    _adb.notify('chats');
  }

  Future<bool> isMember(String chatId, String userId) async {
    final rows = await _db.query('chat_members',
        where: 'chat_id = ? AND user_id = ?', whereArgs: [chatId, userId], limit: 1);
    return rows.isNotEmpty;
  }

  Future<List<Chat>> list() async {
    final rows = await _db.rawQuery('''
      SELECT c.*, m.body AS m_body, m.kind AS m_kind, m.status AS m_status,
             m.is_outgoing AS m_out, m.deleted AS m_deleted,
             COALESCE(sdc.name, u.name) AS m_sender,
             COALESCE(pdc.name, c.title) AS display_title, pu.photo_path AS peer_photo
      FROM chats c
      LEFT JOIN messages m ON m.id = (
        SELECT id FROM messages WHERE chat_id = c.id ORDER BY created_at DESC LIMIT 1)
      LEFT JOIN users u ON u.id = m.sender_id
      LEFT JOIN device_contacts sdc ON sdc.phone = u.phone
      LEFT JOIN users pu ON pu.id = c.peer_id
      LEFT JOIN device_contacts pdc ON pdc.phone = pu.phone
      ORDER BY c.last_message_at DESC, display_title COLLATE NOCASE
    ''');
    return rows.map((r) {
      final kind = r['m_kind'] as String?;
      String? preview;
      if (kind != null) {
        preview = switch (kindFromName(kind)) {
          MessageKind.text || MessageKind.system => r['m_body'] as String?,
          MessageKind.image => 'Photo',
          MessageKind.video => 'Video',
          MessageKind.voice => 'Voice note',
          MessageKind.audio => 'Audio',
          MessageKind.document => 'Document',
        };
        if ((r['m_deleted'] as int? ?? 0) == 1) preview = 'This message was deleted';
        if (r['type'] == 'group' && (r['m_out'] as int? ?? 0) == 0 && r['m_sender'] != null) {
          preview = '${(r['m_sender'] as String).split(' ').first}: $preview';
        }
      }
      return Chat(
        id: r['id'] as String,
        type: r['type'] as String,
        title: (r['display_title'] as String?) ?? (r['title'] as String),
        peerId: r['peer_id'] as String?,
        lastMessageAt: r['last_message_at'] as int,
        unread: r['unread'] as int,
        photoPath: r['peer_photo'] as String?,
        lastPreview: preview,
        lastStatus: r['m_status'] as String?,
        lastOutgoing: (r['m_out'] as int? ?? 0) == 1,
      );
    }).toList();
  }

  Stream<List<Chat>> watchList() async* {
    yield await list();
    await for (final t in _adb.changes) {
      if (t == 'chats' || t == 'messages' || t == 'users') yield await list();
    }
  }

  Future<void> resetUnread(String chatId) async {
    await _db.update('chats', {'unread': 0}, where: 'id = ?', whereArgs: [chatId]);
    _adb.notify('chats');
  }
}
