import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';

final _usageProvider = FutureProvider.autoDispose<({Map<String, int> byKind, int? free})>((ref) async {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return (byKind: <String, int>{}, free: null);
  ref.watch(transfersProvider); // refresh when transfers change
  return (byKind: await s.messages.usageByKind(), free: await s.store.freeBytes());
});

class StorageScreen extends ConsumerWidget {
  const StorageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(currentSessionProvider);
    final usage = ref.watch(_usageProvider).valueOrNull;
    final transfers = ref.watch(transfersProvider).valueOrNull ?? const <Transfer>[];
    final users = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u.displayName};
    final by = usage?.byKind ?? const <String, int>{};
    final videos = by['video'] ?? 0;
    final photos = by['image'] ?? 0;
    final audio = (by['voice'] ?? 0) + (by['audio'] ?? 0);
    final docs = by['document'] ?? 0;
    final total = videos + photos + audio + docs;

    return Scaffold(
      appBar: AppBar(title: const Text('Storage & transfers')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            elevation: 0,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(formatBytes(total), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  if (usage?.free != null) Text('${formatBytes(usage!.free!)} free on phone', style: const TextStyle(fontSize: 12.5)),
                ]),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: SizedBox(
                    height: 10,
                    child: total == 0
                        ? Container(color: RaabtaColors.tealSoft)
                        : Row(children: [
                            if (videos > 0) Expanded(flex: _flex(videos, total), child: Container(color: RaabtaColors.teal)),
                            if (photos > 0) Expanded(flex: _flex(photos, total), child: Container(color: RaabtaColors.marigold)),
                            if (docs > 0) Expanded(flex: _flex(docs, total), child: Container(color: const Color(0xFF6E7FA8))),
                            if (audio > 0) Expanded(flex: _flex(audio, total), child: Container(color: const Color(0xFFC2412D))),
                          ]),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(spacing: 16, runSpacing: 6, children: [
                  _legend(RaabtaColors.teal, 'Videos · ${formatBytes(videos)}'),
                  _legend(RaabtaColors.marigold, 'Photos · ${formatBytes(photos)}'),
                  _legend(const Color(0xFF6E7FA8), 'Documents · ${formatBytes(docs)}'),
                  _legend(const Color(0xFFC2412D), 'Voice/Audio · ${formatBytes(audio)}'),
                ]),
                const SizedBox(height: 12),
                const Text(
                  'Everything is stored only on this phone. No cloud backup — uninstalling the app or changing phones deletes the media.',
                  style: TextStyle(fontSize: 12, height: 1.45),
                ),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 18, 6, 6),
            child: Text('TRANSFER QUEUE · ${transfers.length}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.7)),
          ),
          if (transfers.isEmpty)
            const Card(elevation: 0, child: ListTile(title: Text('No pending transfers'))),
          for (final t in transfers)
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(t.direction == 'out' ? Icons.north_east : Icons.south_west, size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${t.fileName ?? 'File'} ${t.direction == 'out' ? '→' : '←'} ${users[t.peerId] ?? 'Friend'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text('${(t.progress * 100).round()}%'),
                  ]),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: t.progress, minHeight: 5, borderRadius: BorderRadius.circular(999)),
                  const SizedBox(height: 6),
                  Row(children: [
                    Expanded(
                      child: Text(
                        _stateText(t),
                        style: TextStyle(fontSize: 12, color: t.state == TransferState.failed ? RaabtaColors.danger : null),
                      ),
                    ),
                    if (s != null && t.state == TransferState.active && t.direction == 'out')
                      TextButton(onPressed: () => s.engine.pauseOutgoing(t.messageId, t.peerId), child: const Text('Pause')),
                    if (s != null && (t.state == TransferState.paused || t.state == TransferState.failed))
                      TextButton(
                        onPressed: () {
                          if (t.direction == 'out') {
                            s.engine.resumeOutgoing(t.messageId, t.peerId);
                          } else {
                            s.engine.retryIncoming(t.messageId, t.peerId);
                          }
                          s.requestConnection(t.peerId);
                        },
                        child: const Text('Resume'),
                      ),
                  ]),
                ]),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 18, 6, 6),
            child: const Text('FILE SIZE LIMITS', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.7)),
          ),
          Card(
            elevation: 0,
            child: Column(children: [
              for (final e in AppConfig.defaultLimitsBytes.entries)
                ListTile(dense: true, title: Text(_limitName(e.key)), trailing: Text(formatBytes(e.value))),
            ]),
          ),
        ],
      ),
    );
  }

  static int _flex(int v, int total) => (v * 1000 ~/ total).clamp(1, 1000).toInt();

  static String _stateText(Transfer t) => switch (t.state) {
        TransferState.active => '${formatBytes(t.bytesDone)} / ${formatBytes(t.bytesTotal)} · in progress',
        TransferState.queued => t.direction == 'out' ? 'Waiting for your friend to come online' : 'Starting',
        TransferState.paused => 'Paused · ${formatBytes(t.bytesDone)} done',
        TransferState.failed => t.error ?? 'Fail',
        TransferState.done => 'Done',
      };

  static String _limitName(String k) => switch (k) {
        'image' => 'Photos',
        'voice' => 'Voice notes',
        'audio' => 'Audio files',
        'video' => 'Videos',
        _ => 'Documents',
      };

  Widget _legend(Color c, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 6),
        Text(text, style: const TextStyle(fontSize: 13)),
      ]);
}
