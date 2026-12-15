import 'package:flutter/foundation.dart';

/// Tiny logger. Never logs message contents or keys.
void log(String tag, String msg) {
  if (kDebugMode) debugPrint('[$tag] $msg');
}
