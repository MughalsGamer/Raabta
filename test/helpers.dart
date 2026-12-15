import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:raabta/core/ids.dart';
import 'package:raabta/data/db/app_database.dart';
import 'package:raabta/data/repositories/chat_repository.dart';
import 'package:raabta/data/repositories/message_repository.dart';
import 'package:raabta/data/repositories/transfer_repository.dart';
import 'package:raabta/data/repositories/user_repository.dart';
import 'package:raabta/services/platform/media_store.dart';
import 'package:raabta/services/transfer/outbox.dart';
import 'package:raabta/services/transfer/protocol.dart';
import 'package:raabta/services/transfer/transfer_engine.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

bool _ffiReady = false;

DatabaseFactory testDbFactory() {
  if (!_ffiReady) {
    sqfliteFfiInit();
    _ffiReady = true;
  }
  return databaseFactoryFfi;
}

/// One simulated phone: its own SQLite file, media folder and engine.
class TestNode {
  TestNode._(this.id, this.dir, this.db, this.chats, this.messages, this.transfers, this.users, this.store, this.engine,
      this.outbox);

  final String id;
  final Directory dir;
  final AppDatabase db;
  final ChatRepository chats;
  final MessageRepository messages;
  final TransferRepository transfers;
  final UserRepository users;
  final MediaStore store;
  final TransferEngine engine;
  final Outbox outbox;

  static Future<TestNode> create(String id, Directory root, {required String peer}) async {
    final dir = Directory(p.join(root.path, id))..createSync(recursive: true);
    final db = await AppDatabase.open(factory: testDbFactory(), path: p.join(dir.path, 'raabta.db'));
    final chats = ChatRepository(db);
    final messages = MessageRepository(db);
    final transfers = TransferRepository(db);
    final users = UserRepository(db);
    final store = MediaStore(Directory(p.join(dir.path, 'media')));
    await store.init();
    await chats.ensureDm(me: id, peer: peer, title: peer);
    final engine = TransferEngine(
      me: id,
      messages: messages,
      transfers: transfers,
      store: store,
      authorize: (chatId, from) async => chatId == dmChatId(id, from),
    );
    final outbox = Outbox(
      me: id,
      chats: chats,
      messages: messages,
      store: store,
      engine: engine,
      requestConnection: (_) {},
    );
    return TestNode._(id, dir, db, chats, messages, transfers, users, store, engine, outbox);
  }

  Future<void> close() async {
    await engine.dispose();
    await db.close();
  }
}

/// In-memory, ordered, reliable pipe (like an ordered SCTP DataChannel).
class MemPipe implements DataPipe {
  MemPipe(this.peerId, this._onText, this._onBinary, {this.maxMessageSize = 16 * 1024 + 100});

  @override
  final String peerId;
  @override
  final int maxMessageSize;
  final Future<void> Function(String) _onText;
  final Future<void> Function(Uint8List) _onBinary;

  bool open = true;
  int binarySent = 0;
  int? cutAfterBinary;
  final List<String> textLog = [];

  @override
  bool get isOpen => open;

  @override
  void sendText(String text) {
    if (!open) return;
    textLog.add(text);
    Timer.run(() => _onText(text));
  }

  @override
  void sendBinary(Uint8List bytes) {
    if (!open) return;
    binarySent++;
    final cut = cutAfterBinary;
    if (cut != null && binarySent > cut) {
      open = false;
      return;
    }
    final copy = Uint8List.fromList(bytes);
    Timer.run(() => _onBinary(copy));
  }
}

class Link {
  Link(this.ab, this.ba);
  final MemPipe ab; // a -> b
  final MemPipe ba; // b -> a
}

Link connect(TestNode a, TestNode b) {
  final ab = MemPipe(b.id, (t) => b.engine.onText(a.id, t), (x) => b.engine.onBinary(a.id, x));
  final ba = MemPipe(a.id, (t) => a.engine.onText(b.id, t), (x) => a.engine.onBinary(b.id, x));
  a.engine.attach(ab);
  b.engine.attach(ba);
  return Link(ab, ba);
}

Future<void> disconnect(TestNode a, TestNode b, Link link) async {
  link.ab.open = false;
  link.ba.open = false;
  await a.engine.detach(b.id);
  await b.engine.detach(a.id);
}

Future<void> waitFor(Future<bool> Function() cond, {Duration timeout = const Duration(seconds: 20)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (await cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw TimeoutException('condition not met within $timeout');
}

File writeRandomFile(Directory dir, String name, int size) {
  final f = File(p.join(dir.path, name));
  final bytes = Uint8List(size);
  var x = 0x12345678;
  for (var i = 0; i < size; i++) {
    x = (x * 1103515245 + 12345) & 0x7fffffff;
    bytes[i] = x & 0xff;
  }
  f.writeAsBytesSync(bytes);
  return f;
}
