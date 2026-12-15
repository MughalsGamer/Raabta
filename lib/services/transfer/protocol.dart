import 'dart:convert';
import 'dart:typed_data';

/// Abstract bidirectional channel to one friend. Implemented by the WebRTC
/// DataChannel wrapper (PeerLink) and by an in-memory pipe in tests.
abstract class DataPipe {
  String get peerId;
  bool get isOpen;

  /// Largest single message the remote end accepts (from SDP).
  int get maxMessageSize;

  void sendText(String text);
  void sendBinary(Uint8List bytes);
}

/// Control envelope types sent as JSON text frames.
class T {
  static const msg = 'msg';
  static const ack = 'ack';
  static const read = 'read';
  static const typing = 'typing';
  static const file = 'file';
  static const fileReq = 'file-req';
  static const fileAck = 'file-ack';
  static const fileDone = 'file-done';
  static const fileCancel = 'file-cancel';
  static const del = 'del';
  static const delAck = 'del-ack';
  static const avatarReq = 'avatar-req';
  static const avatar = 'avatar';
  static const avatarPart = 'avatar-part';
  static const react = 'react';
  static const chatSet = 'chat-set';
}

String encodeEnvelope(String type, Map<String, dynamic> fields) => jsonEncode({'t': type, ...fields});

Map<String, dynamic>? decodeEnvelope(String text) {
  if (text.length > 256 * 1024) return null;
  try {
    final v = jsonDecode(text);
    if (v is Map<String, dynamic> && v['t'] is String) return v;
  } catch (_) {}
  return null;
}

// ---- Binary chunk frames -----------------------------------------------------
// [16 bytes transfer/message uuid][4 bytes big-endian chunk index][payload]

const int chunkHeaderSize = 20;

Uint8List uuidToBytes(String uuid) {
  final hex = uuid.replaceAll('-', '');
  if (hex.length != 32) throw FormatException('bad uuid');
  final out = Uint8List(16);
  for (var i = 0; i < 16; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String bytesToUuid(Uint8List b) {
  final hex = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

Uint8List encodeChunk(String messageId, int index, Uint8List payload) {
  final out = Uint8List(chunkHeaderSize + payload.length);
  out.setRange(0, 16, uuidToBytes(messageId));
  ByteData.sublistView(out, 16, 20).setUint32(0, index, Endian.big);
  out.setRange(chunkHeaderSize, out.length, payload);
  return out;
}

class ChunkFrame {
  ChunkFrame(this.messageId, this.index, this.payload);
  final String messageId;
  final int index;
  final Uint8List payload;
}

ChunkFrame? decodeChunk(Uint8List frame) {
  if (frame.length < chunkHeaderSize) return null;
  final id = bytesToUuid(Uint8List.sublistView(frame, 0, 16));
  final index = ByteData.sublistView(frame, 16, 20).getUint32(0, Endian.big);
  return ChunkFrame(id, index, Uint8List.sublistView(frame, chunkHeaderSize));
}

/// Picks a chunk size the remote end can take: 16 KB .. 64 KB, multiple of 16 KB.
int negotiateChunkSize(int remoteMaxMessageSize, {int min = 16 * 1024, int max = 64 * 1024}) {
  final usable = remoteMaxMessageSize - chunkHeaderSize - 64;
  if (usable < min) return min;
  final capped = usable > max ? max : usable;
  return (capped ~/ min) * min;
}

final _unsafeName = RegExp(r'[\\/:*?"<>|\x00-\x1F]');

/// Makes a remote-supplied file name safe to use on disk.
String sanitizeFileName(String name) {
  var n = name.replaceAll(_unsafeName, '_').trim();
  n = n.replaceAll(RegExp(r'^\.+'), '');
  if (n.isEmpty) n = 'file';
  if (n.length > 120) {
    final dot = n.lastIndexOf('.');
    final ext = (dot > 0 && n.length - dot <= 10) ? n.substring(dot) : '';
    n = n.substring(0, 120 - ext.length) + ext;
  }
  return n;
}

final _shaRe = RegExp(r'^[0-9a-f]{64}$');
bool isSha256Hex(Object? v) => v is String && _shaRe.hasMatch(v);

final _uuidRe = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
bool isUuid(Object? v) => v is String && _uuidRe.hasMatch(v);
