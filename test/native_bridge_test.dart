import 'package:flutter_test/flutter_test.dart';
import 'package:raabta/services/firebase/presence_service.dart';
import 'package:raabta/services/notify/notification_service.dart';
import 'package:raabta/services/platform/native_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LaunchAction parses native maps', () {
    final a = LaunchAction.fromMap({'action': 'open_chat', 'chatId': 'dm_a_b', 'callId': null});
    expect(a?.action, 'open_chat');
    expect(a?.chatId, 'dm_a_b');
    expect(LaunchAction.fromMap(null), isNull);
    expect(LaunchAction.fromMap({'chatId': 'x'}), isNull);
  });

  test('native calls are safe without the Android code', () async {
    await NativeBridge.playMessageTone();
    expect(await NativeBridge.startKeepAlive(), isFalse);
    final tones = await NativeBridge.getTones();
    expect(tones.keys, containsAll(ToneType.all));
    expect(tones[ToneType.call], 'Default');
    expect(await NativeBridge.nativeVersion(), isNull);
    expect(await NativeBridge.takeLaunchAction(), isNull);
  });

  test('reachable peers count as available', () {
    const bg = PeerPresence(online: false, lastChanged: 1, reachable: true);
    expect(bg.available, isTrue);
    expect(PeerPresence.offline.available, isFalse);
  });

  test('notification ids are stable and positive', () {
    final a = NotificationService.notifIdFor('dm_x_y');
    expect(a, NotificationService.notifIdFor('dm_x_y'));
    expect(a >= 0, isTrue);
  });
}
