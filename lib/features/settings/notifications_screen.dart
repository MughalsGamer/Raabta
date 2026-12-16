import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/theme.dart';
import '../../services/notify/notification_service.dart';
import '../../services/platform/native_bridge.dart';
import '../../state/providers.dart';
import '../../widgets/common.dart';
import 'tone_picker_screen.dart';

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
  Map<String, String> _tones = const {};
  Map<String, String?> _toneUris = const {};
  bool _nativeOk = true;
  int? _nativeVersion;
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
    final uris = await NativeBridge.getToneUris();
    final nativeVersion = await NativeBridge.nativeVersion();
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
      _toneUris = uris;
      _nativeVersion = nativeVersion;
      _nativeOk = nativeVersion != null && nativeVersion >= NativeBridge.expectedNativeVersion;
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
    final r = await Navigator.of(context).push<ToneChoice>(MaterialPageRoute(
      builder: (_) => TonePickerScreen(
        type: type,
        title: ToneType.label(type),
        currentUri: _toneUris[type],
        defaultLabel: 'Raabta default',
      ),
    ));
    if (r == null) return;
    final title = await NativeBridge.setTone(type, r.uri);
    await _load();
    if (mounted && title != null) showSnack(context, '${ToneType.label(type)}: $title');
  }

  Widget _toneTile(String type, IconData icon) => ListTile(
        leading: Icon(icon),
        title: Text(ToneType.label(type)),
        subtitle: Text(_tones[type] ?? 'Default'),
        trailing: IconButton(
          tooltip: 'Play',
          icon: const Icon(Icons.play_circle_outline),
          onPressed: () => NativeBridge.previewTone(_toneUris[type], type: type),
        ),
        onTap: () => _chooseTone(type),
      );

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
                if (!_nativeOk)
                  Card(
                    elevation: 0,
                    color: RaabtaColors.warnBg,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        'The Android part of Raabta is ${_nativeVersion == null ? 'MISSING' : 'OLD (v$_nativeVersion, needs v${NativeBridge.expectedNativeVersion})'} '
                        'in this build, so tones and background notifications won\'t work.\n\n'
                        'On your PC, in the project folder:\n'
                        '1. Copy the whole "tool" folder from the latest zip\n'
                        '2. dart run tool/setup_android.dart  (must say "native v${NativeBridge.expectedNativeVersion}")\n'
                        '3. Stop the app fully (hot reload is not enough)\n'
                        '4. flutter clean  →  flutter pub get  →  flutter run',
                        style: const TextStyle(color: Color(0xFF8A3B22), height: 1.4),
                      ),
                    ),
                  ),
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
                    _toneTile(ToneType.message, Icons.music_note_outlined),
                    _toneTile(ToneType.group, Icons.groups_outlined),
                    _toneTile(ToneType.inchat, Icons.chat_bubble_outline),
                    _toneTile(ToneType.sent, Icons.send_outlined),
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
                    _toneTile(ToneType.call, Icons.ring_volume_outlined),
                    _toneTile(ToneType.video, Icons.videocam_outlined),
                    _toneTile(ToneType.outgoing, Icons.phone_forwarded_outlined),
                    _toneTile(ToneType.reminder, Icons.event_outlined),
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
                        await NativeBridge.requestBatteryExemption();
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
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          FilledButton.tonalIcon(
                            onPressed: () async {
                              final ok = await NativeBridge.openAutostartSettings();
                              if (!ok && context.mounted) {
                                showSnack(context, 'Opened app info — look for "Auto launch" / "Autostart" and "Battery"');
                              }
                            },
                            icon: const Icon(Icons.rocket_launch_outlined),
                            label: const Text('Auto launch settings'),
                          ),
                          OutlinedButton.icon(
                            onPressed: openAppSettings,
                            icon: const Icon(Icons.open_in_new),
                            label: const Text('App info'),
                          ),
                        ]),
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
