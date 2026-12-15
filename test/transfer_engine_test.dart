import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:raabta/core/ids.dart';
import 'package:raabta/data/models/models.dart';
import 'package:raabta/services/platform/media_store.dart';
import 'package:raabta/services/transfer/outbox.dart';
import 'package:raabta/services/transfer/protocol.dart';

import 'helpers.dart';

void main() {
  late Directory tmp;
  late TestNode alice;
  late TestNode bob;
  late String chatId;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('raabta_test');
    alice = await TestNode.create('alice', tmp, peer: 'bob');
    bob = await TestNode.create('bob', tmp, peer: 'alice');
    chatId = dmChatId('alice', 'bob');
  });

  tearDown(() async {
    await alice.close();
    await bob.close();
    await tmp.delete(recursive: true);
  });

  Future<String?> status(TestNode n, String id) async => (await n.messages.get(id))?.status;

  test('text: saved locally first, delivered only after ack', () async {
    final m = await alice.outbox.sendText(chatId, 'Salam Bob');
    expect(await status(alice, m.id), 'pending', reason: 'no connection yet');
    expect(await alice.messages.pendingFor('bob'), hasLength(1));

    connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');
    final got = await bob.messages.get(m.id);
    expect(got!.body, 'Salam Bob');
    expect(got.senderId, 'alice');
    expect(await alice.messages.pendingFor('bob'), isEmpty);
  });

  test('offline queue: messages sent while disconnected flow on reconnect, in order', () async {
    final ids = <String>[];
    for (var i = 0; i < 5; i++) {
      ids.add((await alice.outbox.sendText(chatId, 'msg $i')).id);
    }
    connect(alice, bob);
    await waitFor(() async => (await bob.messages.listForChat(chatId)).length == 5);
    final list = await bob.messages.listForChat(chatId);
    expect(list.map((m) => m.body), ['msg 0', 'msg 1', 'msg 2', 'msg 3', 'msg 4']);
    for (final id in ids) {
      await waitFor(() async => await status(alice, id) == 'delivered');
    }
  });

  test('duplicates: resending after a lost ack does not duplicate', () async {
    final m = await alice.outbox.sendText(chatId, 'once only');
    final link = connect(alice, bob);
    // Drop everything bob says back (ack lost).
    link.ba.open = false;
    await waitFor(() async => (await bob.messages.get(m.id)) != null);
    expect(await status(alice, m.id), 'sent');

    await disconnect(alice, bob, link);
    await alice.messages.recoverAfterRestart(); // simulate app restart
    connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');
    expect((await bob.messages.listForChat(chatId)).where((x) => x.id == m.id), hasLength(1));
  });

  test('read receipts move sender to read', () async {
    final m = await alice.outbox.sendText(chatId, 'parh liya?');
    connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');
    await bob.messages.markChatRead(chatId, 'bob', sendReceipts: true);
    await bob.engine.sendReadReceipts('alice');
    await waitFor(() async => await status(alice, m.id) == 'read');
  });

  test('unauthorized chat ids are rejected', () async {
    connect(alice, bob);
    final fake = encodeEnvelope(T.msg, {
      'id': newId(),
      'chatId': dmChatId('alice', 'carol'),
      'kind': 'text',
      'body': 'injected',
      'ts': nowMs(),
    });
    await bob.engine.onText('alice', fake);
    expect(await bob.messages.listForChat(dmChatId('alice', 'carol')), isEmpty);
  });

  test('file: chunked transfer with flow control and SHA-256 verification', () async {
    final src = writeRandomFile(tmp, 'clip.mp4', 1500 * 1024 + 123); // ~92 chunks of 16 KB
    final m = await alice.outbox.sendFile(chatId, src.path, kind: MessageKind.video);
    connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');

    final media = (await bob.messages.get(m.id))!.media!;
    expect(media.complete, isTrue);
    expect(await File(media.localPath!).length(), await src.length());
    expect(await MediaStore.sha256OfFile(media.localPath!), media.sha256);
    final t = await bob.transfers.get(m.id, 'alice', 'in');
    expect(t!.state, TransferState.done);
    expect(File(bob.store.partPath(m.id)).existsSync(), isFalse, reason: 'partial file renamed');
  });

  test('file: interrupted transfer resumes from last acknowledged chunk', () async {
    final src = writeRandomFile(tmp, 'big.pdf', 2 * 1024 * 1024); // 128 chunks
    final m = await alice.outbox.sendFile(chatId, src.path, kind: MessageKind.document);

    final first = connect(alice, bob);
    first.ab.cutAfterBinary = 50; // connection dies mid-transfer
    await waitFor(() async => !first.ab.open);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await disconnect(alice, bob, first);

    final partial = await bob.transfers.get(m.id, 'alice', 'in');
    expect(partial!.chunksDone, greaterThan(0));
    expect(partial.chunksDone, lessThan(partial.totalChunks));

    // Simulate both apps restarting.
    await alice.transfers.recoverAfterRestart();
    await bob.transfers.recoverAfterRestart();
    await alice.messages.recoverAfterRestart();

    final second = connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');
    expect(second.ab.binarySent, lessThan(partial.totalChunks), reason: 'did not restart from zero');

    final media = (await bob.messages.get(m.id))!.media!;
    expect(await MediaStore.sha256OfFile(media.localPath!), await MediaStore.sha256OfFile(src.path));
  });

  test('file: corrupted data is detected and the transfer fails safely', () async {
    final src = writeRandomFile(tmp, 'photo.jpg', 100 * 1024);
    final m = await alice.outbox.sendFile(chatId, src.path, kind: MessageKind.image);
    // Change the file after hashing: the receiver must notice.
    final stored = (await alice.messages.get(m.id))!.media!.localPath!;
    final bytes = File(stored).readAsBytesSync();
    for (var i = 10; i < 18; i++) {
      bytes[i] = bytes[i] ^ 0xff;
    }
    File(stored).writeAsBytesSync(bytes, flush: true);

    connect(alice, bob);
    await waitFor(() async => (await bob.transfers.get(m.id, 'alice', 'in'))?.state == TransferState.failed);
    final media = (await bob.messages.get(m.id))!.media!;
    expect(media.complete, isFalse);
    await waitFor(() async => await status(alice, m.id) == 'failed');
  });

  test('size limits are enforced before anything is stored', () async {
    final src = writeRandomFile(tmp, 'huge.jpg', 30 * 1024 * 1024);
    await expectLater(
      alice.outbox.sendFile(chatId, src.path, kind: MessageKind.image),
      throwsA(isA<SendException>()),
    );
    expect(await alice.messages.listForChat(chatId), isEmpty);
  });

  test('delete for everyone reaches the friend later and is acknowledged', () async {
    final m = await alice.outbox.sendText(chatId, 'galti se bheja');
    var link = connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');
    await disconnect(alice, bob, link);

    await alice.engine.deleteForEveryone(m.id, ['bob']); // bob offline: queued
    expect((await alice.messages.get(m.id))!.deleted, isTrue);
    expect((await bob.messages.get(m.id))!.deleted, isFalse);

    link = connect(alice, bob);
    await waitFor(() async => (await bob.messages.get(m.id))!.deleted);
    expect((await bob.messages.get(m.id))!.body, isNull);
    await waitFor(() async => (await alice.messages.pendingOps('bob')).isEmpty);
  });

  test('a friend cannot delete my messages', () async {
    final m = await alice.outbox.sendText(chatId, 'mera message');
    connect(alice, bob);
    await waitFor(() async => await status(alice, m.id) == 'delivered');
    await alice.engine.onText('bob', encodeEnvelope(T.del, {'id': m.id}));
    expect((await alice.messages.get(m.id))!.deleted, isFalse);
  });
}
