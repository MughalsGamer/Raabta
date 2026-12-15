import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:raabta/core/ids.dart';
import 'package:raabta/core/phone.dart';
import 'package:raabta/services/transfer/protocol.dart';

void main() {
  group('chunk frames', () {
    test('encode/decode round trip keeps id, index and payload', () {
      final id = newId();
      final payload = Uint8List.fromList(List.generate(1000, (i) => i % 251));
      final frame = encodeChunk(id, 123456, payload);
      expect(frame.length, chunkHeaderSize + 1000);
      final f = decodeChunk(frame)!;
      expect(f.messageId, id);
      expect(f.index, 123456);
      expect(f.payload, payload);
    });

    test('short frames are rejected', () {
      expect(decodeChunk(Uint8List(10)), isNull);
    });

    test('uuid <-> bytes', () {
      final id = newId();
      expect(bytesToUuid(uuidToBytes(id)), id);
      expect(() => uuidToBytes('nope'), throwsFormatException);
    });
  });

  group('validation', () {
    test('file names are sanitised', () {
      expect(sanitizeFileName('../../etc/passwd'), isNot(contains('/')));
      expect(sanitizeFileName('a:b*c?.pdf'), 'a_b_c_.pdf');
      expect(sanitizeFileName(''), 'file');
      expect(sanitizeFileName('...hidden'), 'hidden');
      final long = '${'x' * 300}.mp4';
      final s = sanitizeFileName(long);
      expect(s.length, lessThanOrEqualTo(120));
      expect(s.endsWith('.mp4'), isTrue);
    });

    test('ids and hashes', () {
      expect(isUuid(newId()), isTrue);
      expect(isUuid('x'), isFalse);
      expect(isSha256Hex('a' * 64), isTrue);
      expect(isSha256Hex('A' * 64), isFalse);
    });

    test('envelopes', () {
      expect(decodeEnvelope('{"t":"msg","id":"1"}')!['t'], 'msg');
      expect(decodeEnvelope('not json'), isNull);
      expect(decodeEnvelope('[1,2]'), isNull);
      expect(decodeEnvelope('{"x":1}'), isNull);
    });
  });

  test('chunk size negotiation', () {
    expect(negotiateChunkSize(65536), 48 * 1024);
    expect(negotiateChunkSize(262144), 64 * 1024);
    expect(negotiateChunkSize(1000), 16 * 1024);
    expect(negotiateChunkSize(16 * 1024 + 100), 16 * 1024);
  });

  test('dm chat ids are symmetric', () {
    expect(dmChatId('alice', 'bob'), dmChatId('bob', 'alice'));
    expect(peerFromDmChatId(dmChatId('alice', 'bob'), 'alice'), 'bob');
    expect(peerFromDmChatId(dmChatId('alice', 'bob'), 'carol'), isNull);
  });

  test('phone numbers normalise to E.164 (Pakistan default)', () {
    for (final raw in ['0300 1234567', '03001234567', '300-1234567', '+92 300 1234567', '923001234567', '0092 300 1234567']) {
      expect(PhoneNumbers.normalize(raw), '+923001234567', reason: raw);
    }
    expect(PhoneNumbers.normalize('+1 415 555 2671'), '+14155552671');
    expect(PhoneNumbers.normalize('12'), isNull);
    expect(PhoneNumbers.normalize('abc'), isNull);
    expect(PhoneNumbers.authEmail('+923001234567'), 'p923001234567@phone.raabta.app');
  });
}
