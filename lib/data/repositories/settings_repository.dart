import 'package:sqflite/sqflite.dart';

import '../db/app_database.dart';

/// Non-secret local preferences (secrets go to flutter_secure_storage).
class SettingsRepository {
  SettingsRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  static const themeMode = 'theme_mode'; // system | light | dark
  static const readReceipts = 'read_receipts'; // 1 | 0
  static const allowRelay = 'allow_relay'; // 1 | 0
  static const retentionDays = 'retention_days';

  Future<String?> get(String key) async {
    final rows = await _db.query('local_settings', where: 'key = ?', whereArgs: [key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> set(String key, String value) async {
    await _db.insert('local_settings', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
    _adb.notify('settings');
  }

  Future<bool> getBool(String key, {bool fallback = true}) async {
    final v = await get(key);
    return v == null ? fallback : v == '1';
  }

  Future<void> setBool(String key, bool value) => set(key, value ? '1' : '0');

  Future<int> getInt(String key, int fallback) async => int.tryParse(await get(key) ?? '') ?? fallback;
}
