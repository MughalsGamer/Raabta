import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../db/app_database.dart';
import '../models/models.dart';

class ChatRepository {
  ChatRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  /// Creates (or refreshes) a 1:1 chat. A new chat stays hidden from the
  /// chat list until the first message, like WhatsApp.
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
        await txn.insert('chat_members', {'chat_id': id, 'user_id': u}, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
    _adb.notify('chats');
    return id;
  }

  Future<String> upsertGroup({
    required String groupId,
    required String name,
    required List<String> members,
    String? photoHash,
  }) async {
    final id = groupChatId(groupId);
    await _db.transaction((txn) async {
      await txn.insert(
        'chats',
        {'id': id, 'type': 'group', 'title': name, 'created_at': nowMs()},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await txn.update('chats', {'title': name, 'photo_hash': photoHash}, where: 'id = ?', whereArgs: [id]);
      await txn.delete('chat_members', where: 'chat_id = ?', whereArgs: [id]);
      for (final u in members.toSet()) {
        await txn.insert('chat_members', {'chat_id': id, 'user_id': u});
      }
    });
    _adb.notify('chats');
    return id;
  }

  static const _select = '''
    SELECT c.*, COALESCE(pdc.name, pu.name, c.title) AS display_title,
           COALESCE(pu.photo_path, c.photo_path) AS shown_photo
    FROM chats c
    LEFT JOIN users pu ON pu.id = c.peer_id
    LEFT JOIN device_contacts pdc ON pdc.phone = pu.phone
  ''';

  Chat _fromRow(Map<String, Object?> r, {String? preview, String? status, bool outgoing = false}) => Chat(
        id: r['id'] as String,
        type: r['type'] as String,
        title: (r['display_title'] as String?) ?? (r['title'] as String),
        peerId: r['peer_id'] as String?,
        lastMessageAt: r['last_message_at'] as int,
        unread: r['unread'] as int,
        photoPath: r['shown_photo'] as String?,
        lastPreview: preview,
        lastStatus: status,
        lastOutgoing: outgoing,
        mutedUntil: r['muted_until'] as int? ?? 0,
        favourite: (r['favourite'] as int? ?? 0) == 1,
        listName: r['list_name'] as String?,
        theme: r['theme'] as String?,
        disappearSecs: r['disappear_secs'] as int? ?? 0,
        toneUri: r['tone_uri'] as String?,
        photoHash: r['photo_hash'] as String?,
        photoLocalHash: r['photo_local_hash'] as String?,
      );

  Future<Chat?> get(String chatId) async {
    final rows = await _db.rawQuery('$_select WHERE c.id = ? LIMIT 1', [chatId]);
    if (rows.isEmpty) return null;
    return _fromRow(rows.first);
  }

  Stream<Chat?> watch(String chatId) async* {
    yield await get(chatId);
    await for (final t in _adb.changes) {
      if (t == 'chats' || t == 'users') yield await get(chatId);
    }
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
    final rows =
        await _db.query('chat_members', where: 'chat_id = ? AND user_id = ?', whereArgs: [chatId, userId], limit: 1);
    return rows.isNotEmpty;
  }

  /// Chats for the home list: groups, and 1:1 chats that have messages.
  Future<List<Chat>> list() async {
    final rows = await _db.rawQuery('''
      SELECT c.*, m.body AS m_body, m.kind AS m_kind, m.status AS m_status,
             m.is_outgoing AS m_out, m.deleted AS m_deleted,
             COALESCE(sdc.name, u.name) AS m_sender,
             COALESCE(pdc.name, pu.name, c.title) AS display_title,
             COALESCE(pu.photo_path, c.photo_path) AS shown_photo
      FROM chats c
      LEFT JOIN messages m ON m.id = (
        SELECT id FROM messages WHERE chat_id = c.id ORDER BY created_at DESC LIMIT 1)
      LEFT JOIN users u ON u.id = m.sender_id
      LEFT JOIN device_contacts sdc ON sdc.phone = u.phone
      LEFT JOIN users pu ON pu.id = c.peer_id
      LEFT JOIN device_contacts pdc ON pdc.phone = pu.phone
      WHERE c.hidden = 0 AND (c.type = 'group' OR m.id IS NOT NULL)
      ORDER BY c.last_message_at DESC, display_title COLLATE NOCASE
    ''');
    return rows.map((r) {
      final kind = r['m_kind'] as String?;
      String? preview;
      if (kind != null) {
        preview = switch (kindFromName(kind)) {
          MessageKind.text || MessageKind.system => r['m_body'] as String?,
          MessageKind.image => '📷 Photo',
          MessageKind.video => '🎥 Video',
          MessageKind.voice => '🎤 Voice message',
          MessageKind.audio => '🎵 Audio',
          MessageKind.document => '📄 Document',
        };
        if ((r['m_deleted'] as int? ?? 0) == 1) preview = 'This message was deleted';
        if (r['type'] == 'group' && (r['m_out'] as int? ?? 0) == 0 && r['m_sender'] != null && kind != 'system') {
          preview = '${(r['m_sender'] as String).split(' ').first}: $preview';
        }
      }
      return _fromRow(r,
          preview: preview, status: r['m_status'] as String?, outgoing: (r['m_out'] as int? ?? 0) == 1);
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

  // ---------------------------------------------------------------------------
  // Chat menu settings

  Future<void> _set(String chatId, Map<String, Object?> values) async {
    await _db.update('chats', values, where: 'id = ?', whereArgs: [chatId]);
    _adb.notify('chats');
  }

  /// [until]: 0 = unmute, -1 = always, else epoch ms.
  Future<void> setMuted(String chatId, int until) => _set(chatId, {'muted_until': until});
  Future<void> setFavourite(String chatId, bool v) => _set(chatId, {'favourite': v ? 1 : 0});
  Future<void> setList(String chatId, String? name) => _set(chatId, {'list_name': name});
  Future<void> setTheme(String chatId, String? theme) => _set(chatId, {'theme': theme});
  Future<void> setDisappear(String chatId, int secs) => _set(chatId, {'disappear_secs': secs});
  Future<void> setTone(String chatId, String? uri) => _set(chatId, {'tone_uri': uri});
  Future<void> setHidden(String chatId, bool hidden) => _set(chatId, {'hidden': hidden ? 1 : 0});

  Future<void> setGroupPhotoLocal(String chatId, {required String? path, required String? hash}) =>
      _set(chatId, {'photo_path': path, 'photo_local_hash': hash});

  Future<List<String>> listNames() async {
    final rows = await _db.rawQuery(
        "SELECT DISTINCT list_name FROM chats WHERE list_name IS NOT NULL AND list_name != '' ORDER BY list_name");
    return rows.map((r) => r['list_name'] as String).toList();
  }

  Future<List<Chat>> withDisappearing() async {
    final rows = await _db.rawQuery('$_select WHERE c.disappear_secs > 0');
    return rows.map(_fromRow).toList();
  }

  Future<List<Chat>> groupsNeedingPhoto() async {
    final rows = await _db.rawQuery(
        "$_select WHERE c.type = 'group' AND c.photo_hash IS NOT NULL AND (c.photo_local_hash IS NULL OR c.photo_local_hash != c.photo_hash)");
    return rows.map(_fromRow).toList();
  }
}
