import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/models.dart';
import '../../services/platform/native_bridge.dart';
import '../../services/rtc/call_service.dart';
import '../../state/providers.dart';
import '../../state/session.dart';
import '../../widgets/common.dart';
import '../call/call_screen.dart';
import '../call/calls_screen.dart';
import '../chat/chat_screen.dart';
import '../contacts/contacts_screen.dart';
import '../settings/settings_screen.dart';
import 'background_setup.dart';
import 'chat_list_screen.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _tab = 0;
  RaabtaSession? _session;
  bool _callRouteOpen = false;
  final List<StreamSubscription> _subs = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bind());
  }

  void _bind() {
    final s = ref.read(currentSessionProvider);
    if (s == null) return;
    _session = s;
    s.calls.addListener(_onCallChanged);
    _subs.add(s.engine.incoming.listen((e) => _onIncoming(s, e.message)));
    _subs.add(s.push.foregroundMessages.listen((m) {
      final body = m.notification?.body;
      if (body != null && mounted) showSnack(context, body);
    }));
    _subs.add(s.signaling.keyWarnings.listen((uid) async {
      final u = await s.users.get(uid);
      if (mounted) {
        showSnack(context, '${u?.displayName ?? 'A friend'}\'s security key changed — verify it in Settings › Safety numbers',
            error: true);
      }
    }));
    unawaited(s.contacts.sync());
    // First run: help the user allow background delivery.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(maybeShowBackgroundSetup(context, s));
    });

    // Notification taps (and taps that happened before we were listening).
    _subs.add(NativeBridge.actions.listen(_onLaunchAction));
    unawaited(NativeBridge.takeLaunchAction().then((a) {
      if (a != null) _onLaunchAction(a);
    }));
    // A call that started ringing before this screen existed.
    _onCallChanged();
  }

  void _onLaunchAction(LaunchAction a) {
    final s = _session;
    if (s == null || !mounted) return;
    switch (a.action) {
      case 'open_chat':
        final id = a.chatId;
        if (id == null || id.isEmpty) return;
        final nav = Navigator.of(context);
        nav.popUntil((r) => r.isFirst);
        nav.push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: id)));
      case 'answer_call':
        if (s.calls.phase == CallPhase.incoming && (a.callId == null || a.callId == s.calls.callId)) {
          unawaited(s.calls.accept());
        }
        _onCallChanged();
      case 'show_call':
        _onCallChanged();
    }
  }

  Future<void> _onIncoming(RaabtaSession s, Message m) async {
    if (!mounted || s.openChatId == m.chatId) return;
    final u = await s.users.get(m.senderId);
    final preview = m.kind == MessageKind.text ? (m.body ?? '') : 'New ${m.kind.name}';
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text('${u?.displayName ?? 'Friend'}: $preview', maxLines: 2, overflow: TextOverflow.ellipsis),
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(chatId: m.chatId))),
        ),
      ));
  }

  void _onCallChanged() {
    final calls = _session?.calls;
    if (calls == null || !mounted) return;
    if (calls.phase != CallPhase.idle && calls.phase != CallPhase.ended && !_callRouteOpen) {
      _callRouteOpen = true;
      Navigator.of(context)
          .push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => CallScreen(calls: calls)))
          .then((_) => _callRouteOpen = false);
    }
  }

  @override
  void dispose() {
    _session?.calls.removeListener(_onCallChanged);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      const ChatListScreen(),
      const CallsScreen(),
      const ContactsScreen(),
      const SettingsScreen(),
    ];
    return Scaffold(
      body: IndexedStack(index: _tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), selectedIcon: Icon(Icons.chat_bubble), label: 'Chats'),
          NavigationDestination(icon: Icon(Icons.call_outlined), selectedIcon: Icon(Icons.call), label: 'Calls'),
          NavigationDestination(icon: Icon(Icons.people_outline), selectedIcon: Icon(Icons.people), label: 'Friends'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}
