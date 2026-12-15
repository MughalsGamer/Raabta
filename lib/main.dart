import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'data/db/app_database.dart';
import 'data/repositories/settings_repository.dart';
import 'firebase_options.dart';
import 'services/platform/native_bridge.dart';
import 'state/providers.dart';
import 'state/session.dart';

/// FCM background handler. Runs in a separate isolate when a push arrives
/// while the app is in the background/terminated. Notification pushes are
/// already shown by the system, so nothing to do here. We deliberately do
/// not try to open WebRTC connections in the background (Android/iOS do not
/// allow reliable long-running background networking).
@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Object? startupError;
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);
  } catch (e) {
    startupError = e;
  }
  NativeBridge.init();
  final db = await AppDatabase.open();
  final container = ProviderContainer(overrides: [databaseProvider.overrideWithValue(db)]);

  // Fast start: a signed-in member's session (Firebase listeners + P2P) is
  // started right here, without waiting for any screen. This also makes it
  // work when Android starts the app silently from the background service
  // (after a reboot or when the OS restarted it) and no screen exists.
  if (startupError == null) {
    final user = FirebaseAuth.instance.currentUser;
    if (user != null && await SettingsRepository(db).getBool('member_${user.uid}', fallback: false)) {
      unawaited(container.read(sessionProvider(user.uid).future).then((_) {}, onError: (_) {}));
    }
  }

  // App on screen / closed → presence, notifications, P2P policy.
  AppLifecycleListener(onStateChange: (state) {
    final s = RaabtaSession.active;
    if (s == null) return;
    // A call keeps us "online" even when the user switches apps briefly.
    final fg = state == AppLifecycleState.resumed || s.calls.busy;
    unawaited(s.setForeground(fg));
  });

  runApp(UncontrolledProviderScope(
    container: container,
    child: startupError == null ? const RaabtaApp() : _ConfigErrorApp(startupError.toString()),
  ));
}

class _ConfigErrorApp extends StatelessWidget {
  const _ConfigErrorApp(this.error);
  final String error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Firebase setup is incomplete', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                const Text('Run `flutterfire configure` in the project root (see README), then restart the app.'),
                const SizedBox(height: 12),
                Text(error, style: const TextStyle(color: Colors.red)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
