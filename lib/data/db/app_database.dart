import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Ordered list of migrations. Index 0 upgrades an empty DB to version 1,
/// index 1 upgrades v1 -> v2, and so on. NEVER edit a shipped migration;
/// append a new one instead.
final List<Future<void> Function(DatabaseExecutor db)> migrations = [
  _v1,
  _v2,
  _v3,
  _v4,
];

int get schemaVersion => migrations.length;

Future<void> _v1(DatabaseExecutor db) async {
  await db.execute('''
    CREATE TABLE users (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      sign_pub TEXT,
      pending_sign_pub TEXT,
      verified INTEGER NOT NULL DEFAULT 0,
      key_changed INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL DEFAULT 0
    )''');
  await db.execute('''
    CREATE TABLE chats (
      id TEXT PRIMARY KEY,
      type TEXT NOT NULL CHECK (type IN ('dm','group')),
      title TEXT NOT NULL,
      peer_id TEXT,
      created_at INTEGER NOT NULL,
      last_message_at INTEGER NOT NULL DEFAULT 0,
      unread INTEGER NOT NULL DEFAULT 0
    )''');
  await db.execute('''
    CREATE TABLE chat_members (
      chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
      user_id TEXT NOT NULL,
      PRIMARY KEY (chat_id, user_id)
    )''');
  await db.execute('''
    CREATE TABLE messages (
      id TEXT PRIMARY KEY,
      chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
      sender_id TEXT NOT NULL,
      kind TEXT NOT NULL,
      body TEXT,
      reply_to TEXT,
      created_at INTEGER NOT NULL,
      received_at INTEGER,
      is_outgoing INTEGER NOT NULL,
      status TEXT NOT NULL
    )''');
  await db.execute('''
    CREATE TABLE media (
      message_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
      file_name TEXT NOT NULL,
      mime TEXT NOT NULL,
      size INTEGER NOT NULL,
      sha256 TEXT NOT NULL,
      local_path TEXT,
      complete INTEGER NOT NULL DEFAULT 0,
      duration_ms INTEGER
    )''');
  await db.execute('''
    CREATE TABLE delivery_status (
      message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
      recipient_id TEXT NOT NULL,
      state TEXT NOT NULL,
      attempts INTEGER NOT NULL DEFAULT 0,
      last_attempt_at INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (message_id, recipient_id)
    )''');
  await db.execute('''
    CREATE TABLE transfer_queue (
      message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
      peer_id TEXT NOT NULL,
      direction TEXT NOT NULL CHECK (direction IN ('in','out')),
      state TEXT NOT NULL,
      chunks_done INTEGER NOT NULL DEFAULT 0,
      total_chunks INTEGER NOT NULL,
      chunk_size INTEGER NOT NULL,
      bytes_total INTEGER NOT NULL,
      attempts INTEGER NOT NULL DEFAULT 0,
      error TEXT,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (message_id, peer_id, direction)
    )''');
  await db.execute('''
    CREATE TABLE read_receipts (
      message_id TEXT NOT NULL,
      reader_id TEXT NOT NULL,
      read_at INTEGER NOT NULL,
      synced INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (message_id, reader_id)
    )''');
  await db.execute('''
    CREATE TABLE local_settings (
      key TEXT PRIMARY KEY,
      value TEXT
    )''');
}

Future<void> _v2(DatabaseExecutor db) async {
  await db.execute('ALTER TABLE messages ADD COLUMN forwarded INTEGER NOT NULL DEFAULT 0');
  await db.execute('CREATE INDEX idx_messages_chat_time ON messages(chat_id, created_at)');
  await db.execute('CREATE INDEX idx_delivery_recipient_state ON delivery_status(recipient_id, state)');
  await db.execute('CREATE INDEX idx_transfer_peer_state ON transfer_queue(peer_id, state)');
  await db.execute('CREATE INDEX idx_receipts_synced ON read_receipts(synced)');
}

Future<void> _v3(DatabaseExecutor db) async {
  // Profiles: phone number, about text, profile photo (shared P2P only).
  await db.execute('ALTER TABLE users ADD COLUMN phone TEXT');
  await db.execute('ALTER TABLE users ADD COLUMN about TEXT');
  await db.execute('ALTER TABLE users ADD COLUMN photo_hash TEXT'); // advertised by the friend
  await db.execute('ALTER TABLE users ADD COLUMN photo_path TEXT'); // our local copy
  await db.execute('ALTER TABLE users ADD COLUMN photo_local_hash TEXT');
  await db.execute('CREATE INDEX idx_users_phone ON users(phone)');
  // "Delete for everyone".
  await db.execute('ALTER TABLE messages ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0');
  // Small control messages that must reach a friend later (e.g. deletes).
  await db.execute('''
    CREATE TABLE pending_ops (
      id TEXT NOT NULL,
      peer_id TEXT NOT NULL,
      type TEXT NOT NULL,
      payload TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (id, peer_id)
    )''');
  // Names from the phone's address book (never uploaded).
  await db.execute('''
    CREATE TABLE device_contacts (
      phone TEXT PRIMARY KEY,
      name TEXT NOT NULL
    )''');
}

Future<void> _v4(DatabaseExecutor db) async {
  // Per-chat settings (WhatsApp-style chat menu).
  await db.execute('ALTER TABLE chats ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0');
  await db.execute('ALTER TABLE chats ADD COLUMN muted_until INTEGER NOT NULL DEFAULT 0'); // -1 = always
  await db.execute('ALTER TABLE chats ADD COLUMN favourite INTEGER NOT NULL DEFAULT 0');
  await db.execute('ALTER TABLE chats ADD COLUMN list_name TEXT');
  await db.execute('ALTER TABLE chats ADD COLUMN theme TEXT'); // colour hex or image path
  await db.execute('ALTER TABLE chats ADD COLUMN disappear_secs INTEGER NOT NULL DEFAULT 0');
  await db.execute('ALTER TABLE chats ADD COLUMN tone_uri TEXT'); // custom notification tone
  // Group photo (shared P2P like profile photos).
  await db.execute('ALTER TABLE chats ADD COLUMN photo_hash TEXT');
  await db.execute('ALTER TABLE chats ADD COLUMN photo_path TEXT');
  await db.execute('ALTER TABLE chats ADD COLUMN photo_local_hash TEXT');
  // Messages: star, reactions, events (call link / scheduled call).
  await db.execute('ALTER TABLE messages ADD COLUMN starred INTEGER NOT NULL DEFAULT 0');
  await db.execute('ALTER TABLE messages ADD COLUMN reactions TEXT'); // JSON {uid: emoji}
  await db.execute('ALTER TABLE messages ADD COLUMN extra TEXT'); // JSON event data
  await db.execute('ALTER TABLE users ADD COLUMN blocked INTEGER NOT NULL DEFAULT 0');
  // Empty 1:1 chats were auto-created for every member before v4: hide them.
  await db.execute(
      "UPDATE chats SET hidden = 1 WHERE type = 'dm' AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.chat_id = chats.id)");
}

class AppDatabase {
  AppDatabase._(this.db);

  final Database db;

  final _changes = StreamController<String>.broadcast();

  /// Emits a table name whenever repositories write to it. UI streams
  /// re-query on these ticks (cheap for a 5–7 person app).
  Stream<String> get changes => _changes.stream;

  void notify(String table) {
    if (!_changes.isClosed) _changes.add(table);
  }

  static Future<AppDatabase> open({DatabaseFactory? factory, String? path, int? version}) async {
    final f = factory ?? databaseFactory;
    final dbPath = path ?? p.join(await f.getDatabasesPath(), 'raabta.db');
    final target = version ?? schemaVersion;
    final db = await f.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: target,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        // sqflite runs onCreate/onUpgrade inside a single transaction,
        // so a failed migration leaves the DB at the previous version.
        onCreate: (db, v) async {
          for (var i = 0; i < v; i++) {
            await migrations[i](db);
          }
        },
        onUpgrade: (db, oldV, newV) async {
          for (var i = oldV; i < newV; i++) {
            await migrations[i](db);
          }
        },
      ),
    );
    return AppDatabase._(db);
  }

  Future<void> close() async {
    await _changes.close();
    await db.close();
  }
}
