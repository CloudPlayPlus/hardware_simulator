import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hardware_simulator/hardware_simulator_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('hardware_simulator');
  test('原生触控方法传递会话身份和真实屏幕 ID，失败不冒充可用', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return false;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final platform = MethodChannelHardwareSimulator();
    expect(await platform.prepareMacOSNativeTouch('session-a', 42), isFalse);
    expect(
        await platform.sendMacOSNativeTouch('session-a',
            screenId: 42, touchId: 8, x: .2, y: .7, phase: 'down'),
        isFalse);
    await platform.resetMacOSNativeTouch('session-a', dispose: true);
    expect(calls.map((c) => c.method), [
      'prepareMacOSNativeTouch',
      'sendMacOSNativeTouch',
      'resetMacOSNativeTouch'
    ]);
    expect(calls[0].arguments, {'owner': 'session-a', 'screenId': 42});
    expect(calls[1].arguments['owner'], 'session-a');
    expect(calls[1].arguments['screenId'], 42);
    expect(calls[2].arguments, {'owner': 'session-a', 'dispose': true});
  });
}
