import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme.dart';
import 'features/auth/login_screen.dart';
import 'features/home/home_shell.dart';
import 'features/splash/splash_screen.dart';
import 'state/providers.dart';
import 'widgets/common.dart';

final navigatorKey = GlobalKey<NavigatorState>();

class RaabtaApp extends ConsumerWidget {
  const RaabtaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'RAABTA',
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      scaffoldMessengerKey: rootMessengerKey,
      theme: RaabtaTheme.light(),
      darkTheme: RaabtaTheme.dark(),
      themeMode: ref.watch(themeModeProvider),
      home: const AuthGate(),
    );
  }
}

class AuthGate extends ConsumerWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authUserProvider);
    return auth.when(
      loading: () => const SplashScreen(),
      error: (e, _) => const LoginScreen(),
      data: (user) {
        if (user == null) return const LoginScreen();
        final member = ref.watch(membershipProvider(user.uid));
        return member.when(
          loading: () => const SplashScreen(),
          error: (e, _) => _NotMemberScreen(uid: user.uid),
          data: (ok) => ok ? _SessionGate(uid: user.uid) : _NotMemberScreen(uid: user.uid),
        );
      },
    );
  }
}

class _SessionGate extends ConsumerWidget {
  const _SessionGate({required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider(uid));
    return session.when(
      loading: () => const SplashScreen(status: 'Connecting…'),
      error: (e, _) => Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.cloud_off, size: 48),
                const SizedBox(height: 12),
                Text('Could not start: $e', textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => ref.invalidate(sessionProvider(uid)),
                  child: const Text('Try again'),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (_) => const HomeShell(),
    );
  }
}

class _NotMemberScreen extends ConsumerWidget {
  const _NotMemberScreen({required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.lock_outline, size: 48, color: RaabtaColors.teal),
              const SizedBox(height: 16),
              const Text(
                'This account is not a group member yet.\nRegister again with an invite code.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => ref.invalidate(membershipProvider(uid)),
                child: const Text('Check again'),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () => ref.read(authServiceProvider).signOut(),
                child: const Text('Logout'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
