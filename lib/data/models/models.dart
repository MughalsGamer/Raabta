import 'dart:convert';

/// Plain data models mapped to SQLite rows.

enum MessageKind { text, image, video, voice, audio, document, system }

MessageKind kindFromName(String s) =>
    MessageKind.values.firstWhere((k) => k.name == s, orElse: () => MessageKind.document);

bool kindHasMedia(MessageKind k) => k != MessageKind.text && k != MessageKind.system;

/// Limit key used in AppConfig.defaultLimitsBytes.
String limitKeyFor(MessageKind k) => switch (k) {
      MessageKind.image => 'image',
      MessageKind.voice => 'voice',
      MessageKind.audio => 'audio',
      MessageKind.video => 'video',
      _ => 'document',
    };

/// Per-recipient delivery state of an outgoing message.
/// Order matters: a state may only move forward.
enum DeliveryState { pending, sent, delivered, read, failed }

DeliveryState deliveryFromName(String s) =>
    DeliveryState.values.firstWhere((d) => d.name == s, orElse: () => DeliveryState.pending);

enum TransferState { queued, active, paused, done, failed }

TransferState transferFromName(String s) =>
    TransferState.values.firstWhere((t) => t.name == s, orElse: () => TransferState.queued);

class MediaInfo {
  MediaInfo({
    required this.messageId,
    required this.fileName,
    required this.mime,
    required this.size,
    required this.sha256,
    this.localPath,
    this.complete = false,
    this.durationMs,
  });

  final String messageId;
  final String fileName;
  final String mime;
  final int size;
  final String sha256;
  final String? localPath;
  final bool complete;
  final int? durationMs;

  Map<String, Object?> toRow() => {
        'message_id': messageId,
        'file_name': fileName,
        'mime': mime,
        'size': size,
        'sha256': sha256,
        'local_path': localPath,
        'complete': complete ? 1 : 0,
        'duration_ms': durationMs,
      };

  static MediaInfo fromRow(Map<String, Object?> r) => MediaInfo(
        messageId: r['message_id'] as String,
        fileName: r['file_name'] as String,
        mime: r['mime'] as String,
        size: r['size'] as int,
        sha256: r['sha256'] as String,
        localPath: r['local_path'] as String?,
        complete: (r['complete'] as int? ?? 0) == 1,
        durationMs: r['duration_ms'] as int?,
      );
}

class Message {
  Message({
    required this.id,
    required this.chatId,
    required this.senderId,
    required this.kind,
    required this.createdAt,
    required this.isOutgoing,
    required this.status,
    this.body,
    this.replyToId,
    this.forwarded = false,
    this.media,
    this.transfer,
    this.deliveredCount = 0,
    this.recipientCount = 0,
    this.deleted = false,
    this.starred = false,
    this.reactions = const {},
    this.extra,
  });

  final String id;
  final String chatId;
  final String senderId;
  final MessageKind kind;
  final String? body;
  final String? replyToId;
  final int createdAt;
  final bool isOutgoing;

  /// Outgoing: pending/sent/delivered/read/failed (aggregate over recipients)
  /// Incoming: received/read
  final String status;
  final bool forwarded;
  final MediaInfo? media;
  final Transfer? transfer;
  final int deliveredCount;
  final int recipientCount;

  /// "Delete for everyone" was applied: body/media are gone.
  final bool deleted;

  /// Starred by me (local only).
  final bool starred;

  /// Emoji reactions: user id -> emoji.
  final Map<String, String> reactions;

  /// Event data for special messages, e.g. {type: 'calllink'} or
  /// {type: 'schedule', at: ms, title: ...}.
  final Map<String, dynamic>? extra;

  String? get eventType => extra?['type'] as String?;

  Map<String, Object?> toRow() => {
        'id': id,
        'chat_id': chatId,
        'sender_id': senderId,
        'kind': kind.name,
        'body': body,
        'reply_to': replyToId,
        'created_at': createdAt,
        'is_outgoing': isOutgoing ? 1 : 0,
        'status': status,
        'forwarded': forwarded ? 1 : 0,
        'extra': extra == null ? null : jsonEncode(extra),
      };

  static Map<String, String> _decodeReactions(Object? raw) {
    if (raw is! String || raw.isEmpty) return const {};
    try {
      final v = jsonDecode(raw);
      if (v is Map) return {for (final e in v.entries) e.key.toString(): e.value.toString()};
    } catch (_) {}
    return const {};
  }

  static Map<String, dynamic>? _decodeExtra(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final v = jsonDecode(raw);
      if (v is Map<String, dynamic>) return v;
    } catch (_) {}
    return null;
  }

  static Message fromRow(Map<String, Object?> r, {MediaInfo? media, Transfer? transfer}) => Message(
        id: r['id'] as String,
        chatId: r['chat_id'] as String,
        senderId: r['sender_id'] as String,
        kind: kindFromName(r['kind'] as String),
        body: r['body'] as String?,
        replyToId: r['reply_to'] as String?,
        createdAt: r['created_at'] as int,
        isOutgoing: (r['is_outgoing'] as int) == 1,
        status: r['status'] as String,
        forwarded: (r['forwarded'] as int? ?? 0) == 1,
        media: media,
        transfer: transfer,
        deliveredCount: r['delivered_count'] as int? ?? 0,
        recipientCount: r['recipient_count'] as int? ?? 0,
        deleted: (r['deleted'] as int? ?? 0) == 1,
        starred: (r['starred'] as int? ?? 0) == 1,
        reactions: _decodeReactions(r['reactions']),
        extra: _decodeExtra(r['extra']),
      );
}

class Chat {
  Chat({
    required this.id,
    required this.type,
    required this.title,
    this.peerId,
    this.lastMessageAt = 0,
    this.unread = 0,
    this.lastPreview,
    this.lastStatus,
    this.lastOutgoing = false,
    this.photoPath,
    this.mutedUntil = 0,
    this.favourite = false,
    this.listName,
    this.theme,
    this.disappearSecs = 0,
    this.toneUri,
    this.photoHash,
    this.photoLocalHash,
  });

  final String id;
  final String type; // 'dm' | 'group'
  final String title;
  final String? peerId;
  final int lastMessageAt;
  final int unread;
  final String? lastPreview;
  final String? lastStatus;
  final bool lastOutgoing;

  /// Local copy of the friend's profile photo (1:1) or the group photo.
  final String? photoPath;

  /// 0 = not muted, -1 = always, otherwise epoch ms.
  final int mutedUntil;
  final bool favourite;
  final String? listName;

  /// Wallpaper: '#RRGGBB' or a local image path.
  final String? theme;

  /// Disappearing messages timer (0 = off).
  final int disappearSecs;

  /// Custom notification tone for this chat (content:// uri or 'silent').
  final String? toneUri;

  /// Group photo hash advertised in Firebase / of our local copy.
  final String? photoHash;
  final String? photoLocalHash;

  bool get isGroup => type == 'group';
  bool get isMuted => mutedUntil == -1 || mutedUntil > DateTime.now().millisecondsSinceEpoch;
  bool get needsPhoto => photoHash != null && photoHash != photoLocalHash;
}

class UserProfile {
  UserProfile({
    required this.id,
    required this.name,
    this.signPub,
    this.verified = false,
    this.keyChanged = false,
    this.pendingSignPub,
    this.phone,
    this.about,
    this.photoHash,
    this.photoPath,
    this.photoLocalHash,
    this.contactName,
    this.blocked = false,
  });

  final String id;

  /// Name the friend chose in their profile.
  final String name;

  /// Pinned Ed25519 identity key (base64), trust-on-first-use.
  final String? signPub;
  final bool verified;

  /// True when the server advertises a different key than the pinned one.
  final bool keyChanged;
  final String? pendingSignPub;

  /// E.164 phone number (from their profile; not SMS-verified).
  final String? phone;
  final String? about;

  /// Hash of the photo the friend advertises, and our local copy of it.
  final String? photoHash;
  final String? photoPath;
  final String? photoLocalHash;

  /// Name saved in *this* phone's contacts for that number, if any.
  final String? contactName;

  /// Like WhatsApp: your address-book name wins, else their profile name.
  String get displayName => (contactName != null && contactName!.trim().isNotEmpty) ? contactName! : name;

  bool get needsPhoto => photoHash != null && photoHash != photoLocalHash;

  /// I blocked this person (local only).
  final bool blocked;

  /// Saved in my phone's contacts.
  bool get isContact => contactName != null;

  static UserProfile fromRow(Map<String, Object?> r) => UserProfile(
        id: r['id'] as String,
        name: r['name'] as String,
        signPub: r['sign_pub'] as String?,
        verified: (r['verified'] as int? ?? 0) == 1,
        keyChanged: (r['key_changed'] as int? ?? 0) == 1,
        pendingSignPub: r['pending_sign_pub'] as String?,
        phone: r['phone'] as String?,
        about: r['about'] as String?,
        photoHash: r['photo_hash'] as String?,
        photoPath: r['photo_path'] as String?,
        photoLocalHash: r['photo_local_hash'] as String?,
        contactName: r['contact_name'] as String?,
        blocked: (r['blocked'] as int? ?? 0) == 1,
      );
}

class Transfer {
  Transfer({
    required this.messageId,
    required this.peerId,
    required this.direction,
    required this.state,
    required this.chunksDone,
    required this.totalChunks,
    required this.chunkSize,
    required this.bytesTotal,
    this.attempts = 0,
    this.error,
    this.updatedAt = 0,
    this.fileName,
  });

  final String messageId;
  final String peerId;
  final String direction; // 'out' | 'in'
  final TransferState state;
  final int chunksDone;
  final int totalChunks;
  final int chunkSize;
  final int bytesTotal;
  final int attempts;
  final String? error;
  final int updatedAt;
  final String? fileName;

  double get progress => totalChunks == 0 ? 0 : (chunksDone / totalChunks).clamp(0, 1).toDouble();
  int get bytesDone => (chunksDone * chunkSize).clamp(0, bytesTotal).toInt();

  static Transfer fromRow(Map<String, Object?> r) => Transfer(
        messageId: r['message_id'] as String,
        peerId: r['peer_id'] as String,
        direction: r['direction'] as String,
        state: transferFromName(r['state'] as String),
        chunksDone: r['chunks_done'] as int,
        totalChunks: r['total_chunks'] as int,
        chunkSize: r['chunk_size'] as int,
        bytesTotal: r['bytes_total'] as int,
        attempts: r['attempts'] as int? ?? 0,
        error: r['error'] as String?,
        updatedAt: r['updated_at'] as int? ?? 0,
        fileName: r['file_name'] as String?,
      );
}
