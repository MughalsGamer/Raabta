import 'dart:io';

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../../core/config.dart';
import '../../core/ids.dart';
import '../../data/models/models.dart';
import '../../data/repositories/chat_repository.dart';
import '../../data/repositories/message_repository.dart';
import '../platform/media_store.dart';
import 'transfer_engine.dart';

class SendException implements Exception {
  SendException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Entry point for sending. Always: SQLite first, network second.
class Outbox {
  Outbox({
    required this.me,
    required this.chats,
    required this.messages,
    required this.store,
    required this.engine,
    required this.requestConnection,
    this.isBlocked,
    this.onSent,
    Map<String, int>? limits,
  }) : limits = limits ?? AppConfig.defaultLimitsBytes;

  final String me;
  final ChatRepository chats;
  final MessageRepository messages;
  final MediaStore store;
  final TransferEngine engine;
  final Map<String, int> limits;

  /// Asks the connection layer to reach [peer] (and wake them if offline).
  final void Function(String peer) requestConnection;

  /// Blocked people can't be messaged (unblock first).
  final Future<bool> Function(String peer)? isBlocked;

  /// Called after a message is saved (plays the "sent" sound).
  final void Function(Message m)? onSent;

  Future<List<String>> recipientsFor(String chatId) async {
    final members = await chats.members(chatId);
    if (isGroupChatId(chatId) && !members.contains(me)) {
      throw SendException('You are no longer a member of this group');
    }
    final others = members.where((m) => m != me).toList();
    if (!isGroupChatId(chatId) && others.length == 1 && await (isBlocked?.call(others.first) ?? Future.value(false))) {
      throw SendException('You blocked this contact. Unblock to send a message.');
    }
    return others;
  }

  Future<Message> sendText(String chatId, String text,
      {String? replyToId, bool forwarded = false, Map<String, dynamic>? extra}) async {
    final body = text.trim();
    if (body.isEmpty) throw SendException('Can\'t send an empty message');
    if (body.length > 65536) throw SendException('Message is too long');
    final recipients = await recipientsFor(chatId);
    if (recipients.isEmpty) throw SendException('No other members in this chat');
    final m = Message(
      id: newId(),
      chatId: chatId,
      senderId: me,
      kind: MessageKind.text,
      body: body,
      replyToId: replyToId,
      createdAt: nowMs(),
      isOutgoing: true,
      status: 'pending',
      forwarded: forwarded,
      extra: extra,
    );
    await messages.createOutgoing(message: m, recipients: recipients);
    _dispatch(m, recipients);
    onSent?.call(m);
    return m;
  }

  Future<Message> sendFile(
    String chatId,
    String sourcePath, {
    required MessageKind kind,
    String? caption,
    String? replyToId,
    int? durationMs,
    bool forwarded = false,
    String? fileName,
  }) async {
    final src = File(sourcePath);
    if (!await src.exists()) throw SendException('File not found');
    final size = await src.length();
    final limit = limits[limitKeyFor(kind)] ?? 0;
    if (size == 0) throw SendException('File is empty');
    if (size > limit) {
      throw SendException('File is too large (limit ${limit ~/ (1024 * 1024)} MB)');
    }
    final recipients = await recipientsFor(chatId);
    if (recipients.isEmpty) throw SendException('No other members in this chat');

    final id = newId();
    final name = fileName ?? p.basename(sourcePath);
    final imported = await store.importOutgoing(sourcePath, kind, id, name);
    final mime = lookupMimeType(name) ?? 'application/octet-stream';
    final m = Message(
      id: id,
      chatId: chatId,
      senderId: me,
      kind: kind,
      body: caption?.trim().isEmpty == true ? null : caption?.trim(),
      replyToId: replyToId,
      createdAt: nowMs(),
      isOutgoing: true,
      status: 'pending',
      forwarded: forwarded,
    );
    final media = MediaInfo(
      messageId: id,
      fileName: name,
      mime: mime,
      size: imported.size,
      sha256: imported.sha256,
      localPath: imported.path,
      complete: true,
      durationMs: durationMs,
    );
    await messages.createOutgoing(
      message: m,
      recipients: recipients,
      media: media,
      chunkSize: AppConfig.defaultChunkSize,
    );
    final saved = (await messages.get(id))!;
    _dispatch(saved, recipients);
    onSent?.call(saved);
    return saved;
  }

  /// Forwards an existing message (text or local media) to another chat.
  Future<void> forward(Message original, String targetChatId) async {
    if (original.media == null) {
      await sendText(targetChatId, original.body ?? '', forwarded: true);
      return;
    }
    final path = original.media!.localPath;
    if (path == null || !original.media!.complete) throw SendException('File hasn\'t fully arrived yet');
    await sendFile(targetChatId, path,
        kind: original.kind,
        caption: original.body,
        forwarded: true,
        fileName: original.media!.fileName,
        durationMs: original.media!.durationMs);
  }

  void _dispatch(Message m, List<String> recipients) {
    for (final r in recipients) {
      if (engine.isOpen(r)) {
        engine.sendNow(r, m);
      } else {
        requestConnection(r);
      }
    }
  }
}
