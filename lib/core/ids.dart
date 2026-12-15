import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// Globally unique message / transfer id.
String newId() => _uuid.v4();

/// Deterministic 1:1 chat id, identical on both devices.
String dmChatId(String a, String b) {
  final pair = [a, b]..sort();
  return 'dm_${pair[0]}_${pair[1]}';
}

String groupChatId(String groupId) => 'grp_$groupId';

bool isGroupChatId(String chatId) => chatId.startsWith('grp_');

String groupIdFromChatId(String chatId) => chatId.substring(4);

/// Returns the other participant of a dm chat id, or null.
String? peerFromDmChatId(String chatId, String me) {
  if (!chatId.startsWith('dm_')) return null;
  final rest = chatId.substring(3);
  // Firebase uids never contain '_' (they are [A-Za-z0-9]), so split is safe.
  final parts = rest.split('_');
  if (parts.length != 2) return null;
  if (parts[0] == me) return parts[1];
  if (parts[1] == me) return parts[0];
  return null;
}

int nowMs() => DateTime.now().millisecondsSinceEpoch;
