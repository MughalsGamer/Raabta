import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../services/platform/native_bridge.dart';
import '../../state/session.dart';

/// One-time helper: the three phone settings that decide whether messages
/// and calls arrive while Raabta is closed.
Future<void> maybeShowBackgroundSetup(BuildContext context, RaabtaSession s) async {
  const key = 'bg_setup_v9_done';
  if (await s.settings.getBool(key, fallback: false)) return;
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _BackgroundSetupSheet(),
  );
  await s.settings.setBool(key, true);
}

class _BackgroundSetupSheet extends StatefulWidget {
  const _BackgroundSetupSheet();

  @override
  State<_BackgroundSetupSheet> createState() => _BackgroundSetupSheetState();
}

class _BackgroundSetupSheetState extends State<_BackgroundSetupSheet> with WidgetsBindingObserver {
  bool _notif = false;
  bool _battery = false;
  bool _autostartTapped = false;
  String _maker = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final n = await Permission.notification.isGranted;
    final b = await NativeBridge.isBatteryExempt();
    final m = await NativeBridge.manufacturer();
    if (mounted) {
      setState(() {
        _notif = n;
        _battery = b;
        _maker = m;
      });
    }
  }

  Widget _step(int n, String title, String sub, bool done, VoidCallback onTap) => ListTile(
        leading: CircleAvatar(
          backgroundColor: done ? const Color(0xFF1FA855) : Theme.of(context).colorScheme.primary,
          child: done ? const Icon(Icons.check, color: Colors.white) : Text('$n', style: const TextStyle(color: Colors.white)),
        ),
        title: Text(title),
        subtitle: Text(sub),
        trailing: done ? null : const Icon(Icons.chevron_right),
        onTap: done ? null : onTap,
      );

  @override
  Widget build(BuildContext context) {
    final oem = _maker.isEmpty ? 'your phone' : _maker;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text('Get messages & calls when Raabta is closed',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Do these 3 steps once. Without them the phone may stop Raabta in the background.'),
          ),
          _step(1, 'Allow notifications', 'To show messages and incoming calls', _notif, () async {
            await Permission.notification.request();
            await _refresh();
          }),
          _step(2, 'Battery: Don\'t optimize', 'Tap "Allow" so Android never puts Raabta to sleep', _battery,
              NativeBridge.requestBatteryExemption),
          _step(3, 'Auto launch ($oem)', 'Turn ON Raabta in the list that opens, and allow background activity',
              _autostartTapped, () async {
            await NativeBridge.openAutostartSettings();
            if (mounted) setState(() => _autostartTapped = true);
          }),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text('Tip: in Recent apps, pull Raabta\'s card down (or tap ⋮ › Lock) so it is never cleared.',
                style: TextStyle(fontSize: 12.5, color: Theme.of(context).hintColor)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
            ),
          ),
        ]),
      ),
    );
  }
}
