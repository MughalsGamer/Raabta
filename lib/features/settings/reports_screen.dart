import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../data/models/models.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Admin only: reports that members sent from a chat's ⋮ › Report.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  List<Map<String, dynamic>> _reports = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    try {
      final r = await s.directory.listReports();
      if (mounted) setState(() => _reports = r);
    } catch (e) {
      if (mounted) showSnack(context, 'Couldn\'t load reports: $e', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final u in ref.watch(usersProvider).valueOrNull ?? const <UserProfile>[]) u.id: u.displayName};
    final s = ref.watch(currentSessionProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Reports')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: _reports.isEmpty
                  ? ListView(children: const [
                      Padding(padding: EdgeInsets.all(32), child: Text('No reports. 👍', textAlign: TextAlign.center)),
                    ])
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: _reports.length,
                      itemBuilder: (context, i) {
                        final r = _reports[i];
                        final by = names[r['by']] ?? 'A member';
                        final target = r['target'] == null ? null : (names[r['target']] ?? 'a member');
                        final at = (r['at'] as num?)?.toInt() ?? 0;
                        return Card(
                          elevation: 0,
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('$by reported ${target ?? 'chat "${r['chat']}"'}',
                                  style: const TextStyle(fontWeight: FontWeight.w600)),
                              if (at > 0) Text(formatDateTime(at), style: const TextStyle(fontSize: 12)),
                              const SizedBox(height: 8),
                              Text('${r['reason'] ?? ''}'),
                              if (r['sample'] != null) ...[
                                const SizedBox(height: 8),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text('${r['sample']}', style: const TextStyle(fontSize: 13)),
                                ),
                              ],
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: () async {
                                    await s?.directory.deleteReport(r['id'] as String);
                                    await _load();
                                  },
                                  icon: const Icon(Icons.done),
                                  label: const Text('Resolve'),
                                ),
                              ),
                            ]),
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}
