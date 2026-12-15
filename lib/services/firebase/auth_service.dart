import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';

import '../../core/phone.dart';

class AuthException implements Exception {
  AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Phone number + password auth (no SMS) + invite-only membership.
///
/// Firebase Auth gets a private derived email per number; the number itself
/// is claimed once in /phones/{e164} so nobody can register it twice.
///
/// Membership is the security boundary: Firebase rules only let users that
/// have /members/{uid} read presence, members, groups or send signals.
/// /members/{uid} can only be created in the same write that marks an
/// existing, unused /invites/{code} as used by that uid.
class AuthService {
  AuthService({FirebaseAuth? auth, FirebaseDatabase? db})
      : _auth = auth ?? FirebaseAuth.instance,
        _db = db ?? FirebaseDatabase.instance;

  final FirebaseAuth _auth;
  final FirebaseDatabase _db;

  Stream<User?> authStateChanges() => _auth.authStateChanges();
  User? get currentUser => _auth.currentUser;

  static final _codeRe = RegExp(r'^[A-Z0-9-]{6,24}$');

  /// Key under /logins for a number (hashed so the tree doesn't list numbers).
  static String loginKey(String e164) => sha256.convert(utf8.encode('raabta-login-v1:$e164')).toString();

  Future<void> signIn({required String phone, required String password}) async {
    final e164 = PhoneNumbers.normalize(phone);
    if (e164 == null) throw AuthException('Enter a valid phone number, e.g. 0300 1234567');
    // A number may have been changed in the profile: /logins maps the
    // current number to the account's sign-in email.
    var email = PhoneNumbers.authEmail(e164);
    try {
      final snap = await _db.ref('logins/${loginKey(e164)}').get();
      final v = snap.value;
      if (v is Map) {
        if (v['moved'] == true) {
          throw AuthException('This number was changed to a new one. Log in with your new number.');
        }
        if (v['email'] is String) email = v['email'] as String;
      }
    } on AuthException {
      rethrow;
    } catch (_) {
      // Offline or rules not deployed: fall back to the default mapping.
    }
    try {
      await _auth.signInWithEmailAndPassword(email: email, password: password);
    } on FirebaseAuthException catch (e) {
      throw AuthException(_message(e));
    }
  }

  /// Changes my phone number. Login keeps working with the NEW number
  /// (the old number stops working). Friends see the new number.
  Future<void> changePhone(String newRaw) async {
    final user = _auth.currentUser;
    if (user == null) throw AuthException('Not logged in');
    final e164 = PhoneNumbers.normalize(newRaw);
    if (e164 == null) throw AuthException('Enter a valid phone number, e.g. 0300 1234567');
    final uid = user.uid;
    final oldSnap = await _db.ref('members/$uid/phone').get();
    final old = oldSnap.value as String?;
    if (old == e164) return;
    final taken = await _db.ref('phones/$e164').get();
    if (taken.exists && taken.value != uid) {
      throw AuthException('This number is already used by another RAABTA account');
    }
    try {
      await _db.ref().update({
        'phones/$e164': uid,
        if (old != null) 'phones/$old': null,
        'members/$uid/phone': e164,
        'logins/${loginKey(e164)}': {'uid': uid, 'email': user.email},
        if (old != null) 'logins/${loginKey(old)}': {'uid': uid, 'moved': true},
      });
    } catch (e) {
      final detail = e is FirebaseException ? e.code : e.toString();
      throw AuthException('Couldn\'t change number ($detail). Are the latest database rules published?');
    }
  }

  /// Creates the account and the member profile in one go.
  /// Empty [inviteCode] = first account of the group (becomes admin);
  /// rules allow that only while nobody is a member yet.
  Future<void> register({
    required String name,
    required String phone,
    required String password,
    required String inviteCode,
  }) async {
    final code = inviteCode.trim().toUpperCase();
    final cleanName = name.trim();
    final e164 = PhoneNumbers.normalize(phone);
    if (cleanName.isEmpty || cleanName.length > 40) throw AuthException('Name must be 1–40 characters');
    if (e164 == null) throw AuthException('Enter a valid phone number, e.g. 0300 1234567');
    final founder = code.isEmpty;
    if (!founder && !_codeRe.hasMatch(code)) throw AuthException('Invalid invite code format');
    if (password.length < 8) throw AuthException('Password must be at least 8 characters');

    UserCredential cred;
    try {
      cred = await _auth.createUserWithEmailAndPassword(email: PhoneNumbers.authEmail(e164), password: password);
    } on FirebaseAuthException catch (e) {
      throw AuthException(_message(e));
    }
    final uid = cred.user!.uid;
    try {
      final member = <String, Object?>{
        'name': cleanName,
        'invite': founder ? 'FOUNDER' : code,
        'phone': e164,
        'joinedAt': ServerValue.timestamp,
        if (founder) 'admin': true,
      };
      // Atomic multi-path write; rules check invite + phone ownership inside it.
      await _db.ref().update({
        'phones/$e164': uid,
        'members/$uid': member,
        'logins/${loginKey(e164)}': {'uid': uid, 'email': PhoneNumbers.authEmail(e164)},
        if (!founder) 'invites/$code/usedBy': uid,
      });
      await cred.user!.updateDisplayName(cleanName);
    } catch (e) {
      // Do not leave an orphan account behind.
      try {
        await cred.user!.delete();
      } catch (_) {}
      final detail = e is FirebaseException ? '${e.code}: ${e.message}' : e.toString();
      throw AuthException(founder
          ? 'Couldn\'t create the first (admin) account — the group probably exists already; ask the admin for an invite code ($detail)'
          : 'Invite code is wrong/used, or this number is already registered ($detail)');
    }
  }

  /// True if the signed-in user is the group admin (can create invites).
  Future<bool> isAdmin(String uid) async {
    try {
      final snap = await _db.ref('members/$uid/admin').get();
      return snap.value == true;
    } catch (_) {
      return false;
    }
  }

  /// Admin only: creates a new single-use invite code like YAAR-7K2Q9.
  Future<String> createInvite(String adminUid) async {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no 0/O/1/I
    final rnd = Random.secure();
    for (var attempt = 0; attempt < 5; attempt++) {
      final code = 'YAAR-${List.generate(5, (_) => alphabet[rnd.nextInt(alphabet.length)]).join()}';
      try {
        await _db.ref('invites/$code').set({'createdBy': adminUid, 'createdAt': ServerValue.timestamp});
        return code;
      } catch (_) {
        // collision or permission problem: try another code
      }
    }
    throw AuthException('Couldn\'t create invite code (check internet or admin rights)');
  }

  /// Admin only: all invite codes with who used them (null = unused).
  Future<List<({String code, String? usedBy, int createdAt})>> listInvites() async {
    final snap = await _db.ref('invites').get();
    final v = snap.value;
    if (v is! Map) return [];
    final out = <({String code, String? usedBy, int createdAt})>[];
    v.forEach((k, e) {
      if (e is Map) {
        out.add((code: k.toString(), usedBy: e['usedBy'] as String?, createdAt: (e['createdAt'] as num?)?.toInt() ?? 0));
      }
    });
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  /// True if the signed-in user has a members record.
  Future<bool> isMember(String uid) async {
    try {
      final snap = await _db.ref('members/$uid/name').get();
      return snap.exists;
    } catch (_) {
      return false;
    }
  }

  Future<void> signOut() => _auth.signOut();

  String _message(FirebaseAuthException e) => switch (e.code) {
        'invalid-email' => 'Invalid number',
        'user-disabled' => 'This account is disabled',
        'user-not-found' || 'wrong-password' || 'invalid-credential' => 'Wrong number or password',
        'email-already-in-use' => 'An account with this number already exists — please log in',
        'operation-not-allowed' => 'Enable Email/Password sign-in in Firebase (Authentication › Sign-in method)',
        'weak-password' => 'Password is too weak',
        'network-request-failed' => 'Check your internet connection',
        'too-many-requests' => 'Too many attempts — try again later',
        _ => 'Login failed (${e.code})',
      };
}
