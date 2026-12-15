import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

final _callLogProvider = StreamProvider<List<({Message message, String title, String? peerId})>>((ref) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream.empty();
  return s.messages.watchCallLog();
});

class CallsScreen extends ConsumerWidget {
  const CallsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(_callLogProvider).valueOrNull ?? const [];
    final s = ref.watch(currentSessionProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Calls'), titleSpacing: 20),
      body: log.isEmpty
          ? const Center(child: Text('No calls yet'))
          : ListView.builder(
              itemCount: log.length,
              itemBuilder: (context, i) {
                final e = log[i];
                final text = e.message.body ?? '';
                final missed = text.toLowerCase().contains('missed') || text.contains('reject');
                return ListTile(
                  leading: Avatar(name: e.title, size: 44),
                  title: Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('$text · ${formatChatListTime(e.message.createdAt)} ${formatTime(e.message.createdAt)}',
                      style: TextStyle(color: missed ? RaabtaColors.danger : null)),
                  trailing: e.peerId == null || s == null
                      ? null
                      : Row(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            tooltip: 'Voice call',
                            icon: const Icon(Icons.call_outlined),
                            onPressed: () => s.calls.startCall(e.peerId!, withVideo: false),
                          ),
                          IconButton(
                            tooltip: 'Video call',
                            icon: const Icon(Icons.videocam_outlined),
                            onPressed: () => s.calls.startCall(e.peerId!, withVideo: true),
                          ),
                        ]),
                );
              },
            ),
    );
  }
}
