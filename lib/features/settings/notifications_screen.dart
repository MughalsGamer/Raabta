import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/theme.dart';
import '../../services/notify/notification_service.dart';
import '../../services/platform/native_bridge.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';

/// Settings › Notifications & sounds.
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> with WidgetsBindingObserver {
  bool _enabled = true;
  bool _preview = true;
  bool _inAppSound = true;
  bool _keepAlive = true;
  ToneInfo _tones = const ToneInfo(message: 'Default', call: 'Default');
  bool _notifAllowed = true;
  bool _batteryOk = true;
  bool _fullScreenOk = true;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from Android settings: refresh the status rows.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    final st = s.settings;
    final enabled = await st.getBool(NotificationService.keyEnabled, fallback: true);
    final preview = await st.getBool(NotificationService.keyPreview, fallback: true);
    final inApp = await st.getBool(NotificationService.keyInAppSound, fallback: true);
    final keep = await s.keepAliveEnabled();
    final tones = await NativeBridge.getTones();
    final notif = await Permission.notification.isGranted;
    final battery = await NativeBridge.isBatteryExempt();
    final full = await NativeBridge.canFullScreen();
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _preview = preview;
      _inAppSound = inApp;
      _keepAlive = keep;
      _tones = tones;
      _notifAllowed = notif;
      _batteryOk = battery;
      _fullScreenOk = full;
      _loaded = true;
    });
  }

  Future<void> _setBool(String key, bool v) async {
    await ref.read(currentSessionProvider)?.settings.setBool(key, v);
  }

  Future<void> _chooseTone(String type) async {
    final isCall = type == 'call';
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(isCall ? 'Call ringtone' : 'Message tone',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            ListTile(
              leading: const Icon(Icons.phone_android),
              title: const Text('Phone default'),
              onTap: () => Navigator.pop(ctx, 'default'),
            ),
            ListTile(
              leading: const Icon(Icons.library_music_outlined),
              title: const Text('Choose from phone tones'),
              onTap: () => Navigator.pop(ctx, 'system'),
            ),
            ListTile(
              leading: const Icon(Icons.audio_file_outlined),
              title: const Text('Use my own audio file'),
              subtitle: const Text('MP3 / OGG / M4A — Android 10 or newer'),
              onTap: () => Navigator.pop(ctx, 'file'),
            ),
            ListTile(
              leading: const Icon(Icons.volume_off_outlined),
              title: const Text('Silent'),
              onTap: () => Navigator.pop(ctx, 'silent'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null) return;
    String? title;
    switch (choice) {
      case 'default':
        title = await NativeBridge.setTone(type, null);
      case 'silent':
        title = await NativeBridge.setTone(type, 'silent');
      case 'system':
        final uri = await NativeBridge.pickSystemTone(type);
        if (uri == null) return;
        title = await NativeBridge.setTone(type, uri);
      case 'file':
        final r = await FilePicker.platform.pickFiles(type: FileType.audio);
        final path = r?.files.single.path;
        if (path == null) return;
        title = await NativeBridge.importTone(type, path);
        if (title == null && mounted) {
          showSnack(context, 'Couldn\'t use this file (needs Android 10+ and a normal audio file)', error: true);
          return;
        }
    }
    await _load();
    if (mounted && title != null) showSnack(context, '${isCall ? 'Ringtone' : 'Message tone'}: $title');
  }

  Future<void> _play(String type) async {
    if (type == 'call') {
      await NativeBridge.playRingtone();
      await Future<void>.delayed(const Duration(seconds: 4));
      await NativeBridge.stopRingtone();
    } else {
      await NativeBridge.playMessageTone();
    }
  }

  Future<void> _testNotification() async {
    if (!_notifAllowed) {
      await Permission.notification.request();
      await _load();
    }
    await NativeBridge.showMessage(
      id: 999,
      title: 'Raabta',
      body: 'Test notification — this is how new messages will look',
      chatId: '',
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(currentSessionProvider);
    final allGood = _notifAllowed && _batteryOk && _fullScreenOk && _keepAlive;
    return Scaffold(
      appBar: AppBar(title: const Text('Notifications & sounds')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
              children: [
                _section('Messages'),
                Card(
                  elevation: 0,
                  child: Column(children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.notifications_outlined),
                      title: const Text('Message notifications'),
                      value: _enabled,
                      onChanged: (v) {
                        setState(() => _enabled = v);
                        _setBool(NotificationService.keyEnabled, v);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.music_note_outlined),
                      title: const Text('Notification tone'),
                      subtitle: Text(_tones.message),
                      trailing: IconButton(
                        tooltip: 'Play',
                        icon: const Icon(Icons.play_circle_outline),
                        onPressed: () => _play('message'),
                      ),
                      onTap: () => _chooseTone('message'),
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.short_text),
                      title: const Text('Show message text'),
                      subtitle: const Text('Off: notifications only say "New message"'),
                      value: _preview,
                      onChanged: (v) {
                        setState(() => _preview = v);
                        _setBool(NotificationService.keyPreview, v);
                      },
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.volume_up_outlined),
                      title: const Text('In-app sounds'),
                      subtitle: const Text('Play the tone while the app is open'),
                      value: _inAppSound,
                      onChanged: (v) {
                        setState(() => _inAppSound = v);
                        _setBool(NotificationService.keyInAppSound, v);
                      },
                    ),
                  ]),
                ),
                _section('Calls'),
                Card(
                  elevation: 0,
                  child: Column(children: [
                    ListTile(
                      leading: const Icon(Icons.ring_volume_outlined),
                      title: const Text('Ringtone'),
                      subtitle: Text(_tones.call),
                      trailing: IconButton(
                        tooltip: 'Play 4 seconds',
                        icon: const Icon(Icons.play_circle_outline),
                        onPressed: () => _play('call'),
                      ),
                      onTap: () => _chooseTone('call'),
                    ),
                    _statusTile(
                      icon: Icons.fullscreen,
                      title: 'Full-screen incoming calls',
                      ok: _fullScreenOk,
                      okText: 'Allowed — calls show over the lock screen',
                      badText: 'Not allowed (Android 14+) — calls show only as a notification',
                      onFix: NativeBridge.openFullScreenSettings,
                    ),
                  ]),
                ),
                _section('When the app is closed'),
                Card(
                  elevation: 0,
                  child: Column(children: [
                    SwitchListTile(
                      secondary: const Icon(Icons.sync),
                      title: const Text('Receive when app is closed'),
                      subtitle: const Text(
                          'Keeps a small "Raabta is connected" notification so messages and calls arrive '
                          'after you close or swipe away the app. Uses a little more battery.'),
                      value: _keepAlive,
                      onChanged: s == null
                          ? null
                          : (v) async {
                              setState(() => _keepAlive = v);
                              if (v) await Permission.notification.request();
                              await s.setKeepAlive(v);
                              await _load();
                            },
                    ),
                    _statusTile(
                      icon: Icons.notifications_active_outlined,
                      title: 'Notification permission',
                      ok: _notifAllowed,
                      okText: 'Allowed',
                      badText: 'Blocked — you won\'t see messages or calls',
                      onFix: () async {
                        final st = await Permission.notification.request();
                        if (st.isPermanentlyDenied) await openAppSettings();
                        await _load();
                      },
                    ),
                    _statusTile(
                      icon: Icons.battery_charging_full,
                      title: 'Battery: unrestricted',
                      ok: _batteryOk,
                      okText: 'Android won\'t put Raabta to sleep',
                      badText: 'Android may stop Raabta in the background',
                      onFix: () async {
                        await Permission.ignoreBatteryOptimizations.request();
                        await _load();
                      },
                    ),
                  ]),
                ),
                const SizedBox(height: 12),
                Card(
                  elevation: 0,
                  color: allGood ? RaabtaColors.tealSoft : RaabtaColors.warnBg,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(children: [
                          Icon(Icons.info_outline, color: RaabtaColors.ink),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text('OPPO / Realme / Xiaomi / Vivo phones',
                                style: TextStyle(fontWeight: FontWeight.w600, color: RaabtaColors.ink)),
                          ),
                        ]),
                        const SizedBox(height: 8),
                        const Text(
                          'These phones close background apps on their own. In the app info page turn on:\n'
                          '• Auto launch / Autostart\n'
                          '• Allow background activity\n'
                          '• Battery usage → Don\'t optimize / Unrestricted\n'
                          'Also lock Raabta in Recent apps (pull the card down / tap the lock).\n\n'
                          'Honest note: if the phone itself kills the app, nothing can arrive until it opens '
                          'again — your friends\' messages wait safely in their outbox and are delivered then.',
                          style: TextStyle(color: RaabtaColors.ink, height: 1.4),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: openAppSettings,
                          icon: const Icon(Icons.open_in_new),
                          label: const Text('Open app info'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: _testNotification,
                  icon: const Icon(Icons.notifications_none),
                  label: const Text('Send a test notification'),
                ),
              ],
            ),
    );
  }

  Widget _statusTile({
    required IconData icon,
    required String title,
    required bool ok,
    required String okText,
    required String badText,
    required FutureOr<void> Function() onFix,
  }) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(ok ? okText : badText),
      trailing: ok
          ? const Icon(Icons.check_circle, color: RaabtaColors.online)
          : TextButton(onPressed: () => onFix(), child: const Text('Fix')),
    );
  }

  Widget _section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 18, 6, 6),
        child: Text(t.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 0.7)),
      );
}
