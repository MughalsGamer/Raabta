import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../db/app_database.dart';
import '../models/models.dart';

class UserRepository {
  UserRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  /// Insert/refresh a group member. Identity keys are pinned on first sight
  /// (TOFU). A different advertised key is NOT trusted automatically: it is
  /// parked in pending_sign_pub and the user must accept it.
  Future<void> upsertMember({
    required String id,
    required String name,
    String? advertisedSignPub,
    String? phone,
    String? about,
    String? photoHash,
    bool profileFields = false,
  }) async {
    await _db.transaction((txn) async {
      final rows = await txn.query('users', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) {
        await txn.insert('users', {
          'id': id,
          'name': name,
          'sign_pub': advertisedSignPub,
          'phone': phone,
          'about': about,
          'photo_hash': photoHash,
          'updated_at': nowMs(),
        });
        return;
      }
      final current = rows.first;
      final pinned = current['sign_pub'] as String?;
      final values = <String, Object?>{'name': name, 'updated_at': nowMs()};
      if (profileFields) {
        values['phone'] = phone;
        values['about'] = about;
        values['photo_hash'] = photoHash;
      }
      if (advertisedSignPub != null) {
        if (pinned == null) {
          values['sign_pub'] = advertisedSignPub;
        } else if (pinned != advertisedSignPub) {
          values['pending_sign_pub'] = advertisedSignPub;
          values['key_changed'] = 1;
          values['verified'] = 0;
        } else {
          values['pending_sign_pub'] = null;
          values['key_changed'] = 0;
        }
      }
      await txn.update('users', values, where: 'id = ?', whereArgs: [id]);
    });
    _adb.notify('users');
  }

  Future<void> acceptNewKey(String id) async {
    await _db.rawUpdate(
      'UPDATE users SET sign_pub = pending_sign_pub, pending_sign_pub = NULL, key_changed = 0, verified = 0 '
      'WHERE id = ? AND pending_sign_pub IS NOT NULL',
      [id],
    );
    _adb.notify('users');
  }

  Future<void> setVerified(String id, bool verified) async {
    await _db.update('users', {'verified': verified ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
    _adb.notify('users');
  }

  static const _select = '''
    SELECT u.*, dc.name AS contact_name FROM users u
    LEFT JOIN device_contacts dc ON dc.phone = u.phone
  ''';

  Future<UserProfile?> get(String id) async {
    final rows = await _db.rawQuery('$_select WHERE u.id = ? LIMIT 1', [id]);
    return rows.isEmpty ? null : UserProfile.fromRow(rows.first);
  }

  Future<List<UserProfile>> all() async {
    final rows = await _db.rawQuery('$_select ORDER BY COALESCE(dc.name, u.name) COLLATE NOCASE');
    return rows.map(UserProfile.fromRow).toList();
  }

  Future<UserProfile?> byPhone(String e164) async {
    final rows = await _db.rawQuery('$_select WHERE u.phone = ? LIMIT 1', [e164]);
    return rows.isEmpty ? null : UserProfile.fromRow(rows.first);
  }

  /// Our local copy of a friend's (or our own) profile photo.
  Future<void> setLocalPhoto(String id, {required String? path, required String? hash}) async {
    await _db.update('users', {'photo_path': path, 'photo_local_hash': hash}, where: 'id = ?', whereArgs: [id]);
    _adb.notify('users');
  }

  /// Replaces the cached address book (phone -> name). Stays on this phone.
  Future<void> replaceDeviceContacts(Map<String, String> byPhone) async {
    await _db.transaction((txn) async {
      await txn.delete('device_contacts');
      final batch = txn.batch();
      byPhone.forEach((phone, name) => batch.insert('device_contacts', {'phone': phone, 'name': name},
          conflictAlgorithm: ConflictAlgorithm.replace));
      await batch.commit(noResult: true);
    });
    _adb.notify('users');
    _adb.notify('chats');
  }

  /// Address-book entries that are NOT on RAABTA (for "Invite").
  Future<List<({String phone, String name})>> contactsNotOnApp() async {
    final rows = await _db.rawQuery('''
      SELECT dc.phone, dc.name FROM device_contacts dc
      WHERE NOT EXISTS (SELECT 1 FROM users u WHERE u.phone = dc.phone)
      ORDER BY dc.name COLLATE NOCASE
    ''');
    return rows.map((r) => (phone: r['phone'] as String, name: r['name'] as String)).toList();
  }

  Stream<List<UserProfile>> watchAll() async* {
    yield await all();
    await for (final t in _adb.changes) {
      if (t == 'users') yield await all();
    }
  }

  Future<void> setBlocked(String id, bool blocked) async {
    await _db.update('users', {'blocked': blocked ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
    _adb.notify('users');
  }

  Future<bool> isBlocked(String id) async {
    final rows = await _db.query('users', columns: ['blocked'], where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isNotEmpty && (rows.first['blocked'] as int? ?? 0) == 1;
  }
}
