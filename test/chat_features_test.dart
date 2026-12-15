import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:raabta/core/format.dart';
import 'package:raabta/core/ids.dart';
import 'package:raabta/data/db/app_database.dart';
import 'package:raabta/data/models/models.dart';
import 'package:raabta/data/repositories/chat_repository.dart';
import 'package:raabta/data/repositories/message_repository.dart';
import 'package:raabta/data/repositories/user_repository.dart';

import 'helpers.dart';

void main() {
  late Directory tmp;
  late AppDatabase db;
  late ChatRepository chats;
  late MessageRepository messages;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('raabta_v8');
    db = await AppDatabase.open(factory: testDbFactory(), path: p.join(tmp.path, 'x.db'));
    chats = ChatRepository(db);
    messages = MessageRepository(db);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Message msg(String chatId, {bool out = true, int? at, Map<String, dynamic>? extra}) => Message(
        id: newId(),
        chatId: chatId,
        senderId: out ? 'me' : 'friend',
        kind: MessageKind.text,
        body: 'hello world',
        createdAt: at ?? nowMs(),
        isOutgoing: out,
        status: out ? 'pending' : 'received',
        extra: extra,
      );

  test('empty 1:1 chats stay out of the chat list until the first message', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    expect(await chats.list(), isEmpty);
    await messages.insertIncoming(msg(id, out: false));
    expect((await chats.list()).single.id, id);
  });

  test('deleted chat reappears when a new message arrives', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    await messages.insertIncoming(msg(id, out: false));
    await messages.clearChat(id);
    await chats.setHidden(id, true);
    expect(await chats.list(), isEmpty);
    await messages.insertIncoming(msg(id, out: false));
    expect(await chats.list(), hasLength(1));
  });

  test('reactions: set, change, remove', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    final m = msg(id);
    await messages.createOutgoing(message: m, recipients: ['friend']);
    await messages.setReaction(m.id, 'friend', '❤️');
    await messages.setReaction(m.id, 'me', '😂');
    expect((await messages.get(m.id))!.reactions, {'friend': '❤️', 'me': '😂'});
    await messages.setReaction(m.id, 'friend', '');
    expect((await messages.get(m.id))!.reactions, {'me': '😂'});
  });

  test('clear chat can keep starred messages; search finds text', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    final a = msg(id);
    final b = msg(id);
    await messages.createOutgoing(message: a, recipients: ['friend']);
    await messages.createOutgoing(message: b, recipients: ['friend']);
    expect(await messages.search(id, 'WORLD'), hasLength(2));
    await messages.setStarred([a.id], true);
    await messages.clearChat(id, keepStarred: true);
    final left = await messages.listForChat(id);
    expect(left.single.id, a.id);
    expect(left.single.starred, isTrue);
  });

  test('disappearing messages delete old, non-starred messages', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    final old = msg(id, at: nowMs() - 2 * 86400 * 1000);
    final fresh = msg(id);
    await messages.createOutgoing(message: old, recipients: ['friend']);
    await messages.createOutgoing(message: fresh, recipients: ['friend']);
    await chats.setDisappear(id, 86400);
    final c = (await chats.withDisappearing()).single;
    await messages.deleteOlderThan(c.id, nowMs() - c.disappearSecs * 1000);
    expect((await messages.listForChat(id)).map((m) => m.id), [fresh.id]);
  });

  test('event data (call link / schedule) is stored with the message', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    final m = msg(id, extra: {'type': 'schedule', 'at': 123, 'title': 'Chai'});
    await messages.createOutgoing(message: m, recipients: ['friend']);
    final got = (await messages.get(m.id))!;
    expect(got.eventType, 'schedule');
    expect(got.extra!['title'], 'Chai');
  });

  test('mute, favourite, list and block are saved', () async {
    final id = await chats.ensureDm(me: 'me', peer: 'friend', title: 'Friend');
    await chats.setMuted(id, -1);
    await chats.setFavourite(id, true);
    await chats.setList(id, 'Family');
    final c = (await chats.get(id))!;
    expect(c.isMuted, isTrue);
    expect(c.favourite, isTrue);
    expect(await chats.listNames(), ['Family']);
    final users = UserRepository(db);
    await users.upsertMember(id: 'friend', name: 'Friend');
    await users.setBlocked('friend', true);
    expect(await users.isBlocked('friend'), isTrue);
  });

  test('12-hour time format', () {
    expect(formatClock(DateTime(2026, 1, 1, 0, 5)), '12:05 AM');
    expect(formatClock(DateTime(2026, 1, 1, 12, 0)), '12:00 PM');
    expect(formatClock(DateTime(2026, 1, 1, 21, 41)), '9:41 PM');
  });
}
