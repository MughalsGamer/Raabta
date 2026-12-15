import 'dart:async';

import 'package:firebase_database/firebase_database.dart';

import '../../core/ids.dart';
import '../../data/repositories/chat_repository.dart';
import '../../data/repositories/user_repository.dart';

/// Mirrors the (small) friend directory and the user's groups from Firebase
/// into SQLite, so the UI and the delivery engine work offline.
class DirectoryService {
  DirectoryService(this._db, this._uid, this._users, this._chats);

  final FirebaseDatabase _db;
  final String _uid;
  final UserRepository _users;
  final ChatRepository _chats;

  StreamSubscription<DatabaseEvent>? _membersSub;
  StreamSubscription<DatabaseEvent>? _userGroupsSub;
  final Map<String, StreamSubscription<DatabaseEvent>> _groupSubs = {};

  /// Group id -> member uids (live).
  final Map<String, Set<String>> groupMembers = {};

  void start() {
    _membersSub = _db.ref('members').onValue.listen((e) async {
      final v = e.snapshot.value;
      if (v is! Map) return;
      for (final entry in v.entries) {
        final id = entry.key.toString();
        final m = entry.value;
        if (m is! Map) continue;
        await _users.upsertMember(
          id: id,
          name: (m['name'] as String?) ?? 'Friend',
          advertisedSignPub: m['signPub'] as String?,
          phone: m['phone'] as String?,
          about: m['about'] as String?,
          photoHash: m['photoHash'] as String?,
          profileFields: true,
        );
        // No automatic 1:1 chats: a chat appears only when someone writes.
      }
    }, onError: (_) {});

    _userGroupsSub = _db.ref('userGroups/$_uid').onValue.listen((e) {
      final v = e.snapshot.value;
      final ids = v is Map ? v.keys.map((k) => k.toString()).toSet() : <String>{};
      for (final gid in ids) {
        _groupSubs.putIfAbsent(gid, () => _watchGroup(gid));
      }
      for (final gid in _groupSubs.keys.toList()) {
        if (!ids.contains(gid)) {
          _groupSubs.remove(gid)?.cancel();
          groupMembers.remove(gid);
        }
      }
    }, onError: (_) {});
  }

  StreamSubscription<DatabaseEvent> _watchGroup(String gid) {
    return _db.ref('groups/$gid').onValue.listen((e) async {
      final v = e.snapshot.value;
      if (v is! Map) return;
      final members = (v['members'] is Map) ? (v['members'] as Map).keys.map((k) => k.toString()).toSet() : <String>{};
      groupMembers[gid] = members;
      final photo = v['photoHash'];
      await _chats.upsertGroup(
        groupId: gid,
        name: (v['name'] as String?) ?? 'Group',
        members: members.toList(),
        photoHash: photo is String && photo.length == 64 ? photo : null,
      );
    }, onError: (_) {});
  }

  /// Creates a group in Firebase (metadata only) and adds it to every member.
  Future<String> createGroup(String name, List<String> memberIds) async {
    final gid = _db.ref('groups').push().key!;
    final members = {...memberIds, _uid};
    final updates = <String, Object?>{
      'groups/$gid': {
        'name': name.trim(),
        'createdBy': _uid,
        'createdAt': ServerValue.timestamp,
        'members': {for (final m in members) m: true},
      },
      for (final m in members) 'userGroups/$m/$gid': true,
    };
    await _db.ref().update(updates);
    await _chats.upsertGroup(groupId: gid, name: name.trim(), members: members.toList());
    return groupChatId(gid);
  }

  Future<void> publishMyKey(String signPubB64) async {
    await _db.ref('members/$_uid/signPub').set(signPubB64);
  }

  Future<void> updateMyName(String name) async {
    await _db.ref('members/$_uid/name').set(name.trim());
  }

  Future<void> updateMyAbout(String about) async {
    final t = about.trim();
    await _db.ref('members/$_uid/about').set(t.length > 139 ? t.substring(0, 139) : t);
  }

  /// Only the photo's hash goes to Firebase; the photo travels P2P.
  Future<void> updateMyPhotoHash(String? hash) async {
    final ref = _db.ref('members/$_uid/photoHash');
    if (hash == null) {
      await ref.remove();
    } else {
      await ref.set(hash);
    }
  }

  Future<void> addGroupMembers(String groupId, List<String> uids) async {
    await _db.ref().update({
      for (final u in uids) 'groups/$groupId/members/$u': true,
      for (final u in uids) 'userGroups/$u/$groupId': true,
    });
  }

  Future<void> renameGroup(String groupId, String name) async {
    await _db.ref('groups/$groupId/name').set(name.trim());
  }

  Future<void> setGroupPhotoHash(String groupId, String? hash) async {
    final ref = _db.ref('groups/$groupId/photoHash');
    if (hash == null) {
      await ref.remove();
    } else {
      await ref.set(hash);
    }
  }

  /// Sends a report to the admin(s). Only admins can read /reports.
  Future<void> report({
    required String chatTitle,
    String? targetUid,
    required String reason,
    List<String> sample = const [],
  }) async {
    await _db.ref('reports').push().set({
      'by': _uid,
      'chat': chatTitle.length > 60 ? chatTitle.substring(0, 60) : chatTitle,
      if (targetUid != null) 'target': targetUid,
      'reason': reason.length > 500 ? reason.substring(0, 500) : reason,
      if (sample.isNotEmpty) 'sample': sample.take(5).map((t) => t.length > 300 ? t.substring(0, 300) : t).join('\n'),
      'at': ServerValue.timestamp,
    });
  }

  /// Admin only.
  Future<List<Map<String, dynamic>>> listReports() async {
    final snap = await _db.ref('reports').get();
    final v = snap.value;
    if (v is! Map) return const [];
    final out = <Map<String, dynamic>>[];
    v.forEach((k, r) {
      if (r is Map) out.add({'id': k.toString(), ...r.map((a, b) => MapEntry(a.toString(), b))});
    });
    out.sort((a, b) => ((b['at'] as num?) ?? 0).compareTo((a['at'] as num?) ?? 0));
    return out;
  }

  Future<void> deleteReport(String id) => _db.ref('reports/$id').remove();

  Future<void> leaveGroup(String groupId) async {
    await _db.ref().update({
      'groups/$groupId/members/$_uid': null,
      'userGroups/$_uid/$groupId': null,
    });
  }

  Future<String?> fetchSignPub(String uid) async {
    try {
      final s = await _db.ref('members/$uid/signPub').get();
      return s.value as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> stop() async {
    await _membersSub?.cancel();
    await _userGroupsSub?.cancel();
    for (final s in _groupSubs.values) {
      await s.cancel();
    }
    _groupSubs.clear();
  }
}
