// Patches the Android project that `flutter create` generated so RAABTA can
// build. Safe to run more than once.
//
//   dart run tool/setup_android.dart
//
// What it does:
//   1. minSdk -> 24 (Firebase, WebRTC, record need >= 23)
//   2. Adds the permissions RAABTA uses to AndroidManifest.xml
//   3. Registers the background service, call/boot receivers
//   4. Writes MainActivity.kt + RaabtaNative.kt from tool/android/
//      (cached engine, notifications, custom tones, incoming-call screen,
//      background connection, storage + contacts channels).
//
// Run it from the project root (the folder with pubspec.yaml).
import 'dart:io';

void main() {
  final root = Directory.current.path;
  final appDir = Directory('$root/android/app');
  if (!appDir.existsSync()) {
    stderr.writeln('android/app not found. Run first:\n'
        '  flutter create --org com.raabta --project-name raabta --platforms android .');
    exit(1);
  }
  _patchGradle(appDir);
  _patchManifest(appDir);
  _patchMainActivity(appDir);
  stdout.writeln('\nAndroid project patched. Next: flutterfire configure, then flutter run.');
}

void _patchGradle(Directory appDir) {
  final kts = File('${appDir.path}/build.gradle.kts');
  final groovy = File('${appDir.path}/build.gradle');
  if (kts.existsSync()) {
    var s = kts.readAsStringSync();
    s = s.replaceAll(RegExp(r'minSdk\s*=\s*flutter\.minSdkVersion'), 'minSdk = 24');
    s = s.replaceAll(RegExp(r'minSdk\s*=\s*(1\d|2[0-3])\b'), 'minSdk = 24');
    kts.writeAsStringSync(s);
    stdout.writeln('✓ build.gradle.kts: minSdk = 24');
  } else if (groovy.existsSync()) {
    var s = groovy.readAsStringSync();
    s = s.replaceAll(RegExp(r'minSdkVersion\s+flutter\.minSdkVersion'), 'minSdkVersion 24');
    s = s.replaceAll(RegExp(r'minSdk\s*=\s*flutter\.minSdkVersion'), 'minSdk = 24');
    groovy.writeAsStringSync(s);
    stdout.writeln('✓ build.gradle: minSdkVersion 24');
  } else {
    stderr.writeln('! app build.gradle not found — set minSdk 24 by hand');
  }
}

const _permissions = [
  'android.permission.INTERNET',
  'android.permission.ACCESS_NETWORK_STATE',
  'android.permission.CHANGE_NETWORK_STATE',
  'android.permission.CAMERA',
  'android.permission.RECORD_AUDIO',
  'android.permission.MODIFY_AUDIO_SETTINGS',
  'android.permission.BLUETOOTH_CONNECT',
  'android.permission.POST_NOTIFICATIONS',
  'android.permission.WAKE_LOCK',
  'android.permission.VIBRATE',
  'android.permission.READ_CONTACTS',
  'android.permission.FOREGROUND_SERVICE',
  'android.permission.FOREGROUND_SERVICE_REMOTE_MESSAGING',
  'android.permission.FOREGROUND_SERVICE_DATA_SYNC',
  'android.permission.RECEIVE_BOOT_COMPLETED',
  'android.permission.USE_FULL_SCREEN_INTENT',
  'android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
];

const _components = '''
        <service
            android:name=".KeepAliveService"
            android:exported="false"
            android:foregroundServiceType="remoteMessaging|dataSync" />
        <receiver android:name=".CallActionReceiver" android:exported="false" />
        <receiver android:name=".ReminderReceiver" android:exported="false" />
        <receiver android:name=".BootReceiver" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.BOOT_COMPLETED" />
                <action android:name="android.intent.action.QUICKBOOT_POWERON" />
                <action android:name="android.intent.action.MY_PACKAGE_REPLACED" />
            </intent-filter>
        </receiver>
''';

void _patchManifest(Directory appDir) {
  final f = File('${appDir.path}/src/main/AndroidManifest.xml');
  if (!f.existsSync()) {
    stderr.writeln('! AndroidManifest.xml not found');
    return;
  }
  var s = f.readAsStringSync();
  final missing = _permissions.where((p) => !s.contains('"$p"')).toList();
  if (missing.isNotEmpty) {
    final lines = missing.map((p) => '    <uses-permission android:name="$p"/>').join('\n');
    final m = RegExp(r'<manifest[^>]*>').firstMatch(s);
    if (m == null) {
      stderr.writeln('! <manifest> tag not found');
      return;
    }
    s = s.replaceRange(m.end, m.end, '\n$lines');
  }
  if (!s.contains('.KeepAliveService')) {
    final end = s.lastIndexOf('</application>');
    if (end > 0) s = s.replaceRange(end, end, '$_components    ');
  } else if (!s.contains('.ReminderReceiver')) {
    // Upgrading from v6/v7: add the new receiver only.
    final end = s.lastIndexOf('</application>');
    if (end > 0) {
      s = s.replaceRange(end, end, '        <receiver android:name=".ReminderReceiver" android:exported="false" />\n    ');
    }
  }
  if (!s.contains('android.hardware.camera')) {
    final m = RegExp(r'<manifest[^>]*>').firstMatch(s)!;
    s = s.replaceRange(m.end, m.end,
        '\n    <uses-feature android:name="android.hardware.camera" android:required="false"/>');
  }
  if (!s.contains('android:label="RAABTA"')) {
    s = s.replaceFirst(RegExp(r'android:label="[^"]*"'), 'android:label="RAABTA"');
  }
  f.writeAsStringSync(s);
  stdout.writeln('✓ AndroidManifest.xml: ${missing.length} permissions added');
}

void _patchMainActivity(Directory appDir) {
  final kotlinDir = Directory('${appDir.path}/src/main/kotlin');
  if (!kotlinDir.existsSync()) {
    stderr.writeln('! kotlin source dir not found');
    return;
  }
  final file = kotlinDir
      .listSync(recursive: true)
      .whereType<File>()
      .firstWhere((f) => f.path.endsWith('MainActivity.kt'), orElse: () => File(''));
  if (file.path.isEmpty) {
    stderr.writeln('! MainActivity.kt not found');
    return;
  }
  final pkgLine = file.readAsLinesSync().firstWhere((l) => l.startsWith('package '), orElse: () => 'package com.example.raabta');
  final pkg = pkgLine.substring('package '.length).trim();
  final templates = Directory('tool/android');
  for (final name in ['MainActivity.kt', 'RaabtaNative.kt']) {
    final src = File('${templates.path}/$name');
    if (!src.existsSync()) {
      stderr.writeln('! tool/android/$name missing');
      return;
    }
    final out = File('${file.parent.path}/$name');
    out.writeAsStringSync(src.readAsStringSync().replaceAll('__PACKAGE__', pkg));
  }
  stdout.writeln('✓ MainActivity.kt + RaabtaNative.kt written (package $pkg)');
}
