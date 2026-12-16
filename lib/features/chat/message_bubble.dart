import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../widgets/common.dart';
import '../media/media_preview_screen.dart';

typedef TransferAction = void Function(Message m, Transfer t);

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.isGroup,
    required this.senderName,
    required this.replyTo,
    required this.replyToName,
    required this.onLongPress,
    required this.onPause,
    required this.onResume,
    this.onTap,
    this.onSwipeReply,
    this.onQuoteTap,
    this.onReactionsTap,
    this.onJoinCall,
    this.selected = false,
    this.highlighted = false,
    this.search,
  });

  final Message message;
  final bool isGroup;
  final String senderName;
  final Message? replyTo;
  final String? replyToName;
  final VoidCallback onLongPress;
  final TransferAction onPause;
  final TransferAction onResume;

  /// In selection mode a tap toggles the selection.
  final VoidCallback? onTap;
  final VoidCallback? onSwipeReply;
  final VoidCallback? onQuoteTap;
  final VoidCallback? onReactionsTap;

  /// "Join call" on a call link / scheduled call card.
  final void Function(Message m)? onJoinCall;
  final bool selected;

  /// Briefly highlighted (search result or jumped-to reply).
  final bool highlighted;

  /// Search text to mark inside the message.
  final String? search;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final cc = context.chatColors;
    if (m.kind == MessageKind.system) {
      final isCall = m.senderId != 'system';
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.85),
          decoration: BoxDecoration(color: cc.inBubble, borderRadius: BorderRadius.circular(8)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(isCall ? Icons.call_outlined : Icons.info_outline, size: 14, color: cc.meta),
            const SizedBox(width: 6),
            Flexible(
              child: Text('${m.body ?? ''} · ${formatTime(m.createdAt)}',
                  textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: cc.meta)),
            ),
          ]),
        ),
      );
    }
    final out = m.isOutgoing;
    final maxW = MediaQuery.sizeOf(context).width * 0.78;
    final selColor = Theme.of(context).colorScheme.primary.withValues(alpha: 0.16);

    Widget bubble;
    if (m.deleted) {
      bubble = Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
        decoration: BoxDecoration(color: out ? cc.outBubble : cc.inBubble, borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.block, size: 15, color: cc.meta),
          const SizedBox(width: 6),
          Text(out ? 'You deleted this message' : 'This message was deleted',
              style: TextStyle(fontStyle: FontStyle.italic, color: cc.meta, fontSize: 14)),
          const SizedBox(width: 8),
          Text(formatTime(m.createdAt), style: TextStyle(fontSize: 11, color: cc.meta)),
        ]),
      );
    } else {
      final radius = BorderRadius.only(
        topLeft: Radius.circular(out ? 14 : 4),
        topRight: Radius.circular(out ? 4 : 14),
        bottomLeft: const Radius.circular(14),
        bottomRight: const Radius.circular(14),
      );
      final event = m.eventType;
      bubble = Container(
        constraints: BoxConstraints(maxWidth: maxW),
        margin: EdgeInsets.only(top: 3, bottom: m.reactions.isEmpty ? 3 : 0),
        padding: EdgeInsets.all(m.media != null || event != null ? 4 : 0),
        decoration: BoxDecoration(
          color: out ? cc.outBubble : cc.inBubble,
          borderRadius: radius,
          border: highlighted ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isGroup && !out)
              Padding(
                padding: EdgeInsets.fromLTRB(m.media != null ? 6 : 10, 6, 10, 0),
                child: Text(senderName,
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: _nameColor(senderName))),
              ),
            if (m.forwarded)
              Padding(
                padding: EdgeInsets.fromLTRB(m.media != null ? 6 : 10, 4, 10, 0),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.shortcut, size: 13, color: cc.meta),
                  const SizedBox(width: 4),
                  Text('Forwarded', style: TextStyle(fontSize: 11.5, fontStyle: FontStyle.italic, color: cc.meta)),
                ]),
              ),
            if (m.replyToId != null)
              GestureDetector(
                onTap: onQuoteTap,
                child: replyTo != null
                    ? _ReplyQuote(message: replyTo!, name: replyToName ?? '')
                    : const _MissingQuote(),
              ),
            if (event != null) _EventCard(message: m, onJoin: onJoinCall),
            if (m.media != null) _MediaBlock(message: m, onPause: onPause, onResume: onResume),
            if (event == null && m.body != null && m.body!.isNotEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(m.media != null ? 6 : 10, 6, 10, 0),
                child: _HighlightText(text: m.body!, query: search),
              ),
            _Meta(message: m),
          ],
        ),
      );
      if (m.reactions.isNotEmpty) {
        bubble = Column(
          crossAxisAlignment: out ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            bubble,
            Transform.translate(
              offset: const Offset(0, -4),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: _Reactions(reactions: m.reactions, onTap: onReactionsTap),
              ),
            ),
          ],
        );
      }
    }

    Widget row = Align(
      alignment: out ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(onLongPress: onLongPress, onTap: onTap, child: bubble),
    );
    if (onSwipeReply != null && !m.deleted) row = _SwipeToReply(onReply: onSwipeReply!, child: row);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: onTap,
      onLongPress: onLongPress,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        color: selected ? selColor : Colors.transparent,
        child: row,
      ),
    );
  }

  static Color _nameColor(String name) {
    const colors = [Color(0xFF8A5A0B), Color(0xFF4B2A74), Color(0xFF1F3F73), Color(0xFF7A1F45), Color(0xFF006838)];
    return colors[name.codeUnits.fold<int>(0, (a, b) => a + b) % colors.length];
  }
}

/// Drag a message to the right to reply (like WhatsApp).
class _SwipeToReply extends StatefulWidget {
  const _SwipeToReply({required this.child, required this.onReply});
  final Widget child;
  final VoidCallback onReply;

  @override
  State<_SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<_SwipeToReply> {
  double _dx = 0;
  bool _fired = false;
  static const _trigger = 64.0;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onHorizontalDragUpdate: (d) {
        setState(() => _dx = (_dx + d.delta.dx).clamp(0.0, 90.0).toDouble());
        if (!_fired && _dx >= _trigger) {
          _fired = true;
          HapticFeedback.lightImpact();
        }
      },
      onHorizontalDragEnd: (_) {
        if (_fired) widget.onReply();
        setState(() {
          _dx = 0;
          _fired = false;
        });
      },
      onHorizontalDragCancel: () => setState(() {
        _dx = 0;
        _fired = false;
      }),
      child: Stack(alignment: Alignment.centerLeft, children: [
        Opacity(
          opacity: (_dx / _trigger).clamp(0.0, 1.0).toDouble(),
          child: Padding(
            padding: const EdgeInsets.only(left: 8),
            child: CircleAvatar(
              radius: 15,
              backgroundColor: Theme.of(context).colorScheme.surface,
              child: Icon(Icons.reply, size: 18, color: Theme.of(context).colorScheme.primary),
            ),
          ),
        ),
        AnimatedContainer(
          duration: _dx == 0 ? const Duration(milliseconds: 160) : Duration.zero,
          transform: Matrix4.translationValues(_dx, 0, 0),
          child: widget.child,
        ),
      ]),
    );
  }
}

class _HighlightText extends StatelessWidget {
  const _HighlightText({required this.text, this.query});
  final String text;
  final String? query;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 15, height: 1.35);
    final q = query?.trim().toLowerCase() ?? '';
    if (q.isEmpty) return Text(text, style: style);
    final lower = text.toLowerCase();
    final spans = <TextSpan>[];
    var i = 0;
    while (true) {
      final j = lower.indexOf(q, i);
      if (j < 0) {
        spans.add(TextSpan(text: text.substring(i)));
        break;
      }
      if (j > i) spans.add(TextSpan(text: text.substring(i, j)));
      spans.add(TextSpan(
        text: text.substring(j, j + q.length),
        style: const TextStyle(backgroundColor: Color(0x66FFD54F), fontWeight: FontWeight.w600),
      ));
      i = j + q.length;
    }
    return Text.rich(TextSpan(style: style.copyWith(color: DefaultTextStyle.of(context).style.color), children: spans));
  }
}

class _MissingQuote extends StatelessWidget {
  const _MissingQuote();

  @override
  Widget build(BuildContext context) {
    final cc = context.chatColors;
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 6, 6, 0),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: cc.quote,
        borderRadius: BorderRadius.circular(8),
        border: const Border(left: BorderSide(color: RaabtaColors.marigold, width: 3)),
      ),
      child: Text('Original message is not on this phone',
          style: TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, color: cc.meta)),
    );
  }
}

/// Grouped emoji reactions under a bubble: "❤️ 2  😂".
class _Reactions extends StatelessWidget {
  const _Reactions({required this.reactions, this.onTap});
  final Map<String, String> reactions;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final counts = <String, int>{};
    for (final e in reactions.values) {
      counts[e] = (counts[e] ?? 0) + 1;
    }
    final cc = context.chatColors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: cc.inBubble,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: cc.background, width: 1.5),
          boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 2, offset: Offset(0, 1))],
        ),
        child: Text(
          counts.entries.map((e) => e.value > 1 ? '${e.key} ${e.value}' : e.key).join('  '),
          style: const TextStyle(fontSize: 13),
        ),
      ),
    );
  }
}

/// Call link / scheduled call card.
class _EventCard extends StatelessWidget {
  const _EventCard({required this.message, this.onJoin});
  final Message message;
  final void Function(Message m)? onJoin;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final x = m.extra ?? const {};
    final video = x['video'] == true;
    final cc = context.chatColors;
    final primary = Theme.of(context).colorScheme.primary;
    final schedule = m.eventType == 'schedule';
    final at = x['at'] is int ? x['at'] as int : 0;
    final title = schedule ? ((x['title'] as String?) ?? 'Scheduled call') : '${video ? 'Video' : 'Voice'} call link';
    final sub = schedule
        ? '${formatWhen(at)} · ${video ? 'Video' : 'Voice'} call'
        : (m.isOutgoing ? 'Friends can tap to call you' : 'Tap Join to call');
    final canJoin = !m.isOutgoing || schedule;
    return Container(
      width: 260,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: cc.quote, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: primary,
            child: Icon(schedule ? Icons.event : (video ? Icons.videocam : Icons.call), color: Colors.white, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(sub, style: TextStyle(fontSize: 12, color: cc.meta)),
            ]),
          ),
        ]),
        if (canJoin && onJoin != null) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(38)),
              onPressed: () => onJoin!(m),
              icon: Icon(video ? Icons.videocam_outlined : Icons.call_outlined, size: 18),
              label: Text(schedule ? 'Call now' : 'Join call'),
            ),
          ),
        ],
      ]),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.message});
  final Message message;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final cc = context.chatColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 8, 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (m.starred) ...[Icon(Icons.star, size: 12, color: cc.meta), const SizedBox(width: 3)],
          Text(formatTime(m.createdAt), style: TextStyle(fontSize: 11, color: cc.meta)),
          if (m.isOutgoing) ...[const SizedBox(width: 3), StatusTicks(status: m.status, size: 15)],
        ],
      ),
    );
  }
}

class _ReplyQuote extends StatelessWidget {
  const _ReplyQuote({required this.message, required this.name});
  final Message message;
  final String name;

  @override
  Widget build(BuildContext context) {
    final cc = context.chatColors;
    final text = message.kind == MessageKind.text ? (message.body ?? '') : _kindLabel(message);
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 6, 6, 0),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: cc.quote,
        borderRadius: BorderRadius.circular(8),
        border: const Border(left: BorderSide(color: RaabtaColors.marigold, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: RaabtaColors.marigold)),
          Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: cc.meta)),
        ],
      ),
    );
  }
}

String _kindLabel(Message m) => switch (m.kind) {
      MessageKind.image => 'Photo',
      MessageKind.video => 'Video',
      MessageKind.voice => 'Voice note',
      MessageKind.audio => 'Audio · ${m.media?.fileName ?? ''}',
      MessageKind.document => m.media?.fileName ?? 'Document',
      _ => m.body ?? '',
    };

class _MediaBlock extends StatelessWidget {
  const _MediaBlock({required this.message, required this.onPause, required this.onResume});
  final Message message;
  final TransferAction onPause;
  final TransferAction onResume;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final media = m.media!;
    final ready = media.complete && media.localPath != null;
    final t = m.transfer;
    final showTransfer = t != null && t.state != TransferState.done && !(m.isOutgoing && m.status == 'delivered');

    Widget body;
    switch (m.kind) {
      case MessageKind.image:
        body = GestureDetector(
          onTap: ready
              ? () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MediaPreviewScreen(message: m)))
              : null,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: ready
                ? Image.file(File(media.localPath!), width: 240, height: 240, fit: BoxFit.cover, cacheWidth: 600,
                    errorBuilder: (_, __, ___) => _placeholder(context, Icons.broken_image_outlined, 'Can\'t open photo'))
                : _placeholder(context, Icons.image_outlined, '${media.fileName} · ${formatBytes(media.size)}'),
          ),
        );
      case MessageKind.video:
        body = GestureDetector(
          onTap: ready ? () => OpenFilex.open(media.localPath!) : null,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Stack(alignment: Alignment.center, children: [
              _placeholder(context, Icons.movie_outlined, '${media.fileName} · ${formatBytes(media.size)}'),
              if (ready)
                Container(
                  width: 52,
                  height: 52,
                  decoration: const BoxDecoration(color: Color(0x9E0C1817), shape: BoxShape.circle),
                  child: const Icon(Icons.play_arrow, color: Colors.white, size: 30),
                ),
            ]),
          ),
        );
      case MessageKind.voice:
      case MessageKind.audio:
        body = ready
            ? VoicePlayer(path: media.localPath!, title: m.kind == MessageKind.audio ? media.fileName : null)
            : _fileRow(context, Icons.mic_none, m.kind == MessageKind.voice ? 'Voice note' : media.fileName, media.size);
      default:
        body = InkWell(
          onTap: ready ? () => OpenFilex.open(media.localPath!) : null,
          child: _fileRow(context, null, media.fileName, media.size, verified: ready),
        );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        body,
        if (showTransfer) _TransferLine(message: m, transfer: t, onPause: onPause, onResume: onResume),
      ],
    );
  }

  Widget _placeholder(BuildContext context, IconData icon, String label) {
    final cc = context.chatColors;
    return Container(
      width: 240,
      height: 160,
      color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF15211F) : const Color(0xFFBFD8D2),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 34, color: cc.meta),
        const SizedBox(height: 8),
        Text(label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cc.meta)),
      ]),
    );
  }

  Widget _fileRow(BuildContext context, IconData? icon, String name, int size, {bool verified = false}) {
    final cc = context.chatColors;
    final isPdf = name.toLowerCase().endsWith('.pdf');
    return Container(
      width: 260,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: cc.quote, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Container(
          width: 38,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: icon != null ? RaabtaColors.teal : (isPdf ? const Color(0xFFC2412D) : const Color(0xFF6E7FA8)),
            borderRadius: BorderRadius.circular(6),
          ),
          child: icon != null
              ? Icon(icon, color: Colors.white, size: 20)
              : Text(_ext(name), style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
            const SizedBox(height: 2),
            Text('${formatBytes(size)}${verified ? ' · SHA-256 verified' : ''}', style: TextStyle(fontSize: 12, color: cc.meta)),
          ]),
        ),
      ]),
    );
  }

  static String _ext(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || name.length - dot > 6) return 'FILE';
    return name.substring(dot + 1).toUpperCase();
  }
}

class _TransferLine extends StatelessWidget {
  const _TransferLine({required this.message, required this.transfer, required this.onPause, required this.onResume});
  final Message message;
  final Transfer transfer;
  final TransferAction onPause;
  final TransferAction onResume;

  @override
  Widget build(BuildContext context) {
    final t = transfer;
    final cc = context.chatColors;
    final pct = (t.progress * 100).round();
    final out = t.direction == 'out';
    String label = '';
    Color color = cc.meta;
    Widget? action;
    switch (t.state) {
      case TransferState.active:
        label = '${out ? 'Sending' : 'Receiving'} $pct% · ${formatBytes(t.bytesDone)} / ${formatBytes(t.bytesTotal)}';
        if (out) action = _btn(context, Icons.pause, 'Pause', () => onPause(message, t));
      case TransferState.queued:
        label = out ? 'Waiting for your friend to come online' : 'Starting…';
      case TransferState.paused:
        label = 'Paused at $pct%';
        action = _btn(context, Icons.refresh, 'Resume', () => onResume(message, t));
      case TransferState.failed:
        label = t.error ?? 'Transfer fail';
        color = RaabtaColors.danger;
        action = _btn(context, Icons.refresh, 'Retry', () => onResume(message, t));
      case TransferState.done:
        label = 'Done';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
      child: SizedBox(
        width: 240,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (t.state == TransferState.active || t.state == TransferState.paused)
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(value: t.progress, minHeight: 5),
            ),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(child: Text(label, style: TextStyle(fontSize: 11.5, color: color))),
            if (action != null) action,
          ]),
        ]),
      ),
    );
  }

  Widget _btn(BuildContext context, IconData icon, String label, VoidCallback onTap) {
    return TextButton.icon(
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(44, 36),
      ),
      onPressed: onTap,
      icon: Icon(icon, size: 16),
      label: Text(label, style: const TextStyle(fontSize: 12)),
    );
  }
}

/// Inline audio player for voice notes and audio files (just_audio).
class VoicePlayer extends StatefulWidget {
  const VoicePlayer({super.key, required this.path, this.title});
  final String path;
  final String? title;

  @override
  State<VoicePlayer> createState() => _VoicePlayerState();
}

class _VoicePlayerState extends State<VoicePlayer> {
  AudioPlayer? _player;
  Duration _pos = Duration.zero;
  Duration _dur = Duration.zero;
  bool _playing = false;
  final List<StreamSubscription> _subs = [];

  Future<void> _toggle() async {
    var p = _player;
    if (p == null) {
      p = _player = AudioPlayer();
      try {
        final d = await p.setFilePath(widget.path);
        _dur = d ?? Duration.zero;
      } catch (_) {
        if (mounted) showSnack(context, 'Can\'t play audio', error: true);
        return;
      }
      _subs.add(p.positionStream.listen((d) {
        if (mounted) setState(() => _pos = d);
      }));
      _subs.add(p.playerStateStream.listen((s) {
        if (s.processingState == ProcessingState.completed) {
          _player?.pause();
          _player?.seek(Duration.zero);
        }
        if (mounted) setState(() => _playing = s.playing && s.processingState != ProcessingState.completed);
      }));
    }
    if (_playing) {
      await p.pause();
    } else {
      await p.play();
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cc = context.chatColors;
    final progress = _dur.inMilliseconds == 0 ? 0.0 : (_pos.inMilliseconds / _dur.inMilliseconds).clamp(0.0, 1.0).toDouble();
    return SizedBox(
      width: 250,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 8, 0),
        child: Row(children: [
          IconButton.filled(
            tooltip: _playing ? 'Pause' : 'Play',
            onPressed: _toggle,
            icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (widget.title != null)
                Text(widget.title!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(trackHeight: 3, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
                child: Slider(
                  value: progress,
                  onChanged: _player == null ? null : (v) => _player!.seek(Duration(milliseconds: (v * _dur.inMilliseconds).round())),
                ),
              ),
              Text('${formatDuration(_pos)} / ${formatDuration(_dur)}', style: TextStyle(fontSize: 11, color: cc.meta)),
            ]),
          ),
        ]),
      ),
    );
  }
}
