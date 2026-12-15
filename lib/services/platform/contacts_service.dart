import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/phone.dart';
import '../../data/repositories/user_repository.dart';

/// Reads the phone's address book (Android ContactsContract via MainActivity)
/// and caches "number -> name" locally so RAABTA can show friends by the
/// names you saved, like WhatsApp. Nothing from the address book is uploaded.
class ContactsSync {
  ContactsSync(this._users);

  final UserRepository _users;
  static const _channel = MethodChannel('raabta/contacts');

  /// Returns false if permission was denied.
  Future<bool> sync({bool askPermission = true}) async {
    var status = await Permission.contacts.status;
    if (!status.isGranted && askPermission) status = await Permission.contacts.request();
    if (!status.isGranted) return false;
    try {
      final raw = await _channel.invokeListMethod<dynamic>('list') ?? const [];
      final byPhone = <String, String>{};
      for (final e in raw) {
        if (e is! Map) continue;
        final phone = PhoneNumbers.normalize('${e['phone'] ?? ''}');
        final name = '${e['name'] ?? ''}'.trim();
        if (phone == null || name.isEmpty) continue;
        byPhone.putIfAbsent(phone, () => name);
      }
      await _users.replaceDeviceContacts(byPhone);
      return true;
    } on MissingPluginException {
      // MainActivity not patched yet (run tool/setup_android.dart).
      return false;
    } on PlatformException {
      return false;
    }
  }
}
