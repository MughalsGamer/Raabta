import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:raabta/core/ids.dart';
import 'package:raabta/data/db/app_database.dart';
import 'package:raabta/data/models/models.dart';
import 'package:raabta/data/repositories/chat_repository.dart';
import 'package:raabta/data/repositories/message_repository.dart';
import 'package:raabta/data/repositories/user_repository.dart';

import 'helpers.dart';

void main() {
  late Directory tmp;

  setUp(() async => tmp = await Directory.systemTemp.createTemp('raabta_db'));
  tearDown(() async => tmp.delete(recursive: true));

  Message msg(String chatId, {bool out = true, String? id}) => Message(
        id: id ?? newId(),
        chatId: chatId,
        senderId: out ? 'me' : 'friend',
        kind: MessageKind.text,
        body: 'hi',
        createdAt: nowMs(),
        isOutgoing: out,
        status: out ? 'pending' : 'received',
      );

  test('migration v1 -> v2 keeps existing data and adds columns/indexes', () async {
    final path = p.join(tmp.path, 'm.db');
    final v1 = await AppDatabase.open(factory: testDbFactory(), path: path, version: 1);
    await v1.db.insert('chats', {'id': 'c1', 'type': 'dm', 'title': 'Ali', 'created_at': 1});
    await v1.db.insert('messages', {
      'id': 'm1', 'chat_id': 'c1', 'sender_id': 'a', 'kind': 'text', 'body': 'old',
      'created_at': 1, 'is_outgoing': 0, 'status': 'received',
    });
    await v1.close();

    final v2 = await AppDatabase.open(factory: testDbFactory(), path: path);
    expect(await v2.db.getVersion(), schemaVersion);
    final rows = await v2.db.query('messages');
    expect(rows.single['body'], 'old');
    expect(rows.single['forwarded'], 0);
    final idx = await v2.db.rawQuery("SELECT name FROM sqlite_master WHERE type='index' AND name='idx_messages_chat_time'");
    expect(idx, hasLength(1));
    await v2.close();
  });

  test('incoming duplicates are ignored', () async {
    final db = await AppDatabase.open(factory: testDbFactory(), path: p.join(tmp.path, 'd.db'));
    final chats = ChatRepository(db);
    final messages = MessageRepository(db);
    final chatId = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    final m = msg(chatId, out: false);
    expect(await messages.insertIncoming(m), isTrue);
    expect(await messages.insertIncoming(m), isFalse);
    expect(await messages.listForChat(chatId), hasLength(1));
    expect((await chats.get(chatId))!.unread, 1);
    await db.close();
  });

  test('delivery state only moves forward; aggregate status for groups', () async {
    final db = await AppDatabase.open(factory: testDbFactory(), path: p.join(tmp.path, 's.db'));
    final chats = ChatRepository(db);
    final messages = MessageRepository(db);
    final chatId = await chats.upsertGroup(groupId: 'g1', name: 'Yaar', members: ['me', 'a', 'b']);
    final m = msg(chatId);
    await messages.createOutgoing(message: m, recipients: ['a', 'b']);
    expect((await messages.get(m.id))!.status, 'pending');

    await messages.markDelivery(m.id, 'a', DeliveryState.delivered);
    expect((await messages.get(m.id))!.status, 'sent'); // b still pending
    await messages.markDelivery(m.id, 'b', DeliveryState.read);
    await messages.markDelivery(m.id, 'b', DeliveryState.delivered); // late ack must not go backwards
    expect((await messages.get(m.id))!.status, 'delivered');
    await messages.markDelivery(m.id, 'a', DeliveryState.read);
    expect((await messages.get(m.id))!.status, 'read');

    expect(await messages.markDelivery(m.id, 'stranger', DeliveryState.read), isFalse);
    await db.close();
  });

  test('crash recovery turns unacknowledged "sent" back into pending', () async {
    final db = await AppDatabase.open(factory: testDbFactory(), path: p.join(tmp.path, 'r.db'));
    final chats = ChatRepository(db);
    final messages = MessageRepository(db);
    final chatId = await chats.ensureDm(me: 'me', peer: 'friend', title: 'F');
    final m = msg(chatId);
    await messages.createOutgoing(message: m, recipients: ['friend']);
    await messages.markAttempt(m.id, 'friend');
    expect((await messages.get(m.id))!.status, 'sent');
    await messages.recoverAfterRestart();
    expect((await messages.get(m.id))!.status, 'sent', reason: 'aggregate recomputed lazily');
    expect(await messages.pendingFor('friend'), hasLength(1));
    await db.close();
  });

  test('identity keys are pinned (TOFU) and changes need user approval', () async {
    final db = await AppDatabase.open(factory: testDbFactory(), path: p.join(tmp.path, 'u.db'));
    final users = UserRepository(db);
    await users.upsertMember(id: 'ali', name: 'Ali', advertisedSignPub: 'KEY1');
    expect((await users.get('ali'))!.signPub, 'KEY1');
    await users.upsertMember(id: 'ali', name: 'Ali', advertisedSignPub: 'KEY2');
    final u = (await users.get('ali'))!;
    expect(u.signPub, 'KEY1', reason: 'not silently replaced');
    expect(u.keyChanged, isTrue);
    await users.acceptNewKey('ali');
    final accepted = (await users.get('ali'))!;
    expect(accepted.signPub, 'KEY2');
    expect(accepted.keyChanged, isFalse);
    await db.close();
  });
}
