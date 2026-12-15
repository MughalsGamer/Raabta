import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db/app_database.dart';
import '../data/models/models.dart';
import '../data/repositories/settings_repository.dart';
import '../services/firebase/auth_service.dart';
import '../services/firebase/presence_service.dart';
import '../services/rtc/peer_manager.dart';
import 'session.dart';

/// Overridden in main() with the opened database.
final databaseProvider = Provider<AppDatabase>((ref) => throw UnimplementedError());

final authServiceProvider = Provider<AuthService>((ref) => AuthService());

final authUserProvider = StreamProvider<User?>((ref) => ref.watch(authServiceProvider).authStateChanges());

/// Membership check for the signed-in user (invite redeemed?).
/// Cached on the phone so reopening the app does not wait for the network;
/// the server is re-checked quietly in the background.
final membershipProvider = FutureProvider.family<bool, String>((ref, uid) async {
  final auth = ref.watch(authServiceProvider);
  final settings = SettingsRepository(ref.watch(databaseProvider));
  final key = 'member_$uid';
  if (await settings.getBool(key, fallback: false)) {
    unawaited(auth.isMember(uid).then((ok) async {
      if (!ok) await settings.setBool(key, false);
    }).catchError((Object _) {}));
    return true;
  }
  final ok = await auth.isMember(uid);
  if (ok) await settings.setBool(key, true);
  return ok;
});

/// The running session for a signed-in member. Invalidate it on logout.
final sessionProvider = FutureProvider.family<RaabtaSession, String>((ref, uid) async {
  final s = await RaabtaSession.start(uid, ref.watch(databaseProvider));
  ref.onDispose(() => s.dispose());
  return s;
});

/// Convenience: the current session or null.
final currentSessionProvider = Provider<RaabtaSession?>((ref) {
  final user = ref.watch(authUserProvider).valueOrNull;
  if (user == null) return null;
  return ref.watch(sessionProvider(user.uid)).valueOrNull;
});

RaabtaSession sessionOf(WidgetRef ref) {
  final s = ref.read(currentSessionProvider);
  if (s == null) throw StateError('No active session');
  return s;
}

final chatListProvider = StreamProvider<List<Chat>>((ref) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream.empty();
  return s.chats.watchList();
});

/// One chat's settings/title/photo, live.
final chatProvider = StreamProvider.family<Chat?, String>((ref, chatId) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream.empty();
  return s.chats.watch(chatId);
});

final starredProvider = StreamProvider<List<Message>>((ref) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream.empty();
  return s.messages.watchStarred();
});

final chatMessagesProvider = StreamProvider.family<List<Message>, String>((ref, chatId) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream.empty();
  return s.messages.watchChat(chatId);
});

final usersProvider = StreamProvider<List<UserProfile>>((ref) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream.empty();
  return s.users.watchAll();
});

final presenceProvider = StreamProvider<Map<String, PeerPresence>>((ref) async* {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return;
  yield s.presence.current;
  yield* s.presence.stream;
});

final linkStatesProvider = StreamProvider<Map<String, LinkState>>((ref) async* {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return;
  yield s.peers.current;
  yield* s.peers.states;
});

final transfersProvider = StreamProvider<List<Transfer>>((ref) {
  final s = ref.watch(currentSessionProvider);
  if (s == null) return const Stream<List<Transfer>>.empty();
  return s.transfers.watchOpen();
});

/// Theme mode persisted in local_settings.
class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier(this._settings) : super(ThemeMode.system) {
    _load();
  }
  final SettingsRepository _settings;

  Future<void> _load() async {
    final v = await _settings.get(SettingsRepository.themeMode);
    state = switch (v) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system };
  }

  Future<void> set(ThemeMode mode) async {
    state = mode;
    await _settings.set(SettingsRepository.themeMode, mode.name);
  }
}

final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, ThemeMode>((ref) {
  return ThemeModeNotifier(SettingsRepository(ref.watch(databaseProvider)));
});
