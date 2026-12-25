import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hardware_simulator/hardware_simulator.dart';
import 'package:hardware_simulator/hardware_simulator_method_channel.dart';
import 'package:hardware_simulator/hardware_simulator_platform_interface.dart';

class _LegacyWindowsTextInputPlatform extends HardwareSimulatorPlatform {
  int listenerAdds = 0;
  int listenerRemoves = 0;
  int captureStarts = 0;
  int captureStops = 0;

  @override
  void addWindowsTextInputDecision(
    WindowsTextInputDecisionCallback callback,
  ) {
    listenerAdds += 1;
  }

  @override
  void removeWindowsTextInputDecision(
    WindowsTextInputDecisionCallback callback,
  ) {
    listenerRemoves += 1;
  }

  @override
  Future<bool> startWindowsTextInputDecisionCapture() async {
    captureStarts += 1;
    return true;
  }

  @override
  Future<void> stopWindowsTextInputDecisionCapture() async {
    captureStops += 1;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  MethodChannelHardwareSimulator platform = MethodChannelHardwareSimulator();
  const MethodChannel channel = MethodChannel('hardware_simulator');

  test('KeyPress sends Windows key codes and awaits the native reply',
      () async {
    final calls = <MethodCall>[];
    final reply = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return reply.future;
    });

    var completed = false;
    final down = platform.performKeyEvent(0x5B, true).then((_) {
      completed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);
    reply.complete(null);
    await down;
    await platform.performKeyEvent(0x5B, false);

    expect(calls.map((call) => call.method), ['KeyPress', 'KeyPress']);
    expect(calls.map((call) => call.arguments), [
      {'code': 0x5B, 'isDown': true},
      {'code': 0x5B, 'isDown': false},
    ]);
  });

  test('absolute moves include diagnostics only while opted in', () async {
    final mouse = MethodChannelHardwareSimulator();
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    await mouse.performMouseMoveAbsl(0.25, 0.75, 2);
    mouse.windowsMappingDiagnostics = true;
    await mouse.performMouseMoveAbsl(0.25, 0.75, 2);
    mouse.windowsMappingDiagnostics = false;
    await mouse.performMouseMoveAbsl(0.25, 0.75, 2);
    final point = {'x': 0.25, 'y': 0.75, 'screenId': 2};
    expect(calls.map((call) => call.arguments), [
      point,
      {...point, 'traceMapping': true},
      point,
    ]);
  });

  test('timed absolute moves reuse one reply and accept old null replies',
      () async {
    final calls = <MethodCall>[];
    const timing = <String, Object>{
      'nativeUs': 9000000000,
      'route': 'local',
      'attempts': 1,
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return calls.length == 1 && Platform.isWindows ? timing : null;
    });
    final mouse = HWMouse();
    final result = await mouse.traceMouseMoveAbsl(0.25, 0.75, 2);
    expect(result, Platform.isWindows ? timing : null);
    expect(await mouse.traceMouseMoveAbsl(0.25, 0.75, 2), isNull);
    await platform.performMouseMoveAbsl(0.25, 0.75, 2);
    const point = {'x': 0.25, 'y': 0.75, 'screenId': 2};
    final traced = {
      ...point,
      if (Platform.isWindows) 'traceMapping': true,
      if (Platform.isWindows) 'traceTiming': true,
    };
    expect(calls.map((call) => call.method), List.filled(3, 'mouseMoveA'));
    expect(calls.map((call) => call.arguments), [traced, traced, point]);
  });

  test('shortcut heartbeat acknowledges exact owner and challenge', () async {
    MethodCall? sent;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      sent = call;
      return null;
    });
    await platform.acknowledgeMacOSSystemShortcutCapture('owner-A', 7);
    expect(sent?.method, 'acknowledgeMacOSSystemShortcutCapture');
    expect(sent?.arguments, {'owner': 'owner-A', 'challenge': 7});
  });

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        return '42';
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('service uninstall waits for native completion and propagates failure',
      () async {
    final native = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'unregisterService');
      return native.future;
    });
    var completed = false;
    final pending = platform.unregisterService();
    unawaited(pending.then((_) {
      completed = true;
    }, onError: (Object _) {}));
    final failure = expectLater(pending, throwsA(isA<PlatformException>()));
    await pumpEventQueue();
    expect(completed, isFalse);
    native.completeError(
        PlatformException(code: 'service_uninstall_failed', details: 5));
    await failure;
  }, skip: !Platform.isWindows);

  test('Linux forwards managed sender only for requested native capture',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final capture = MethodChannelHardwareSimulator();
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    try {
      await capture.lockCursorWithRelativeSender(42);
      expect(calls.last.arguments['relativeSender'], 42);
      await capture.unlockCursor();
      await capture.lockCursor();
      expect(
          (calls.last.arguments as Map).containsKey('relativeSender'), isFalse);
      await capture.unlockCursor();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('Linux shared capture API filters pending and stale native input',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final capture = MethodChannelHardwareSimulator();
    final calls = <MethodCall>[];
    final states = <bool>[];
    final movement = <List<double>>[];
    final subscription = capture.pointerCaptureChanges.listen(states.add);
    capture.addCursorMoved((dx, dy) => movement.add([dx, dy]));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    Future<void> emit(String method, Map<String, dynamic> args) =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
                channel.name,
                const StandardMethodCodec()
                    .encodeMethodCall(MethodCall(method, args)),
                null);
    try {
      await capture.lockCursor();
      final first = (calls.last.arguments as Map)['generation'];
      await emit(
          'onLinuxPointerMotion', {'generation': first, 'dx': 1.0, 'dy': 2.0});
      expect(movement, isEmpty);
      await emit(
          'onLinuxPointerCapture', {'generation': first, 'locked': true});
      await emit(
          'onLinuxPointerMotion', {'generation': first, 'dx': 1.0, 'dy': 2.0});
      expect(states, [true]);
      expect(movement, [
        [1.0, 2.0]
      ]);
      await capture.unlockCursorAndReseed(0.25, 0.75);
      expect(calls.last.method, 'unlockCursorAndReseed');
      expect((calls.last.arguments as Map)['x'], 0.25);
      expect((calls.last.arguments as Map)['y'], 0.75);
      expect((calls.last.arguments as Map)['generation'], first);
      expect(states, [true, false]);
      await emit(
          'onLinuxPointerCapture', {'generation': first, 'locked': false});
      expect(states, [true, false]);
      await capture.lockCursor();
      final second = (calls.last.arguments as Map)['generation'];
      expect(second, isNot(first));
      await emit(
          'onLinuxPointerCapture', {'generation': first, 'locked': true});
      await emit(
          'onLinuxPointerMotion', {'generation': first, 'dx': 3.0, 'dy': 4.0});
      expect(states, [true, false]);
      expect(movement, hasLength(1));
      await emit(
          'onLinuxPointerCapture', {'generation': second, 'locked': true});
      await emit(
          'onLinuxPointerCapture', {'generation': second, 'locked': false});
      await emit(
          'onLinuxPointerMotion', {'generation': second, 'dx': 3.0, 'dy': 4.0});
      expect(states, [true, false, true, false]);
      expect(movement, hasLength(1));
      await emit(
          'onLinuxPointerCapture', {'generation': second, 'locked': true});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'lockCursor') {
          throw PlatformException(code: 'invalid_sender');
        }
        return null;
      });
      await expectLater(capture.lockCursorWithRelativeSender(999),
          throwsA(isA<PlatformException>()));
      expect(states, [true, false, true, false, true, false]);
      await emit(
          'onLinuxPointerMotion', {'generation': second, 'dx': 9.0, 'dy': 9.0});
      expect(movement, hasLength(1));

      await capture.unlockCursor();
    } finally {
      await subscription.cancel();
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('getPlatformVersion', () async {
    expect(await platform.getPlatformVersion(), '42');
  });

  test('unified text input API delegates to legacy Windows overrides',
      () async {
    final legacy = _LegacyWindowsTextInputPlatform();
    void listener(TextInputDecision _) {}

    legacy.addTextInputDecision(listener);
    legacy.removeTextInputDecision(listener);

    expect(await legacy.startTextInputDecisionCapture(), isTrue);
    await legacy.stopTextInputDecisionCapture();
    expect(legacy.listenerAdds, 1);
    expect(legacy.listenerRemoves, 1);
    expect(legacy.captureStarts, 1);
    expect(legacy.captureStops, 1);
  });

  test('performTextInput sends committed text without transformation',
      () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return null;
      },
    );

    await platform.performTextInput('你好 👋');

    expect(calls, hasLength(1));
    expect(calls.single.method, 'performTextInput');
    expect(calls.single.arguments, {'text': '你好 👋'});
  });

  test('pointer contact-up carries the edit-focus request id', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return null;
      },
    );

    await platform.performMouseClick(
      1,
      false,
      editFocusRequestId: 41,
    );
    await platform.performTouchEvent(
      0.25,
      0.75,
      2,
      false,
      1,
      editFocusRequestId: 42,
    );
    await platform.performPenEvent(
      0.5,
      0.6,
      false,
      false,
      0.8,
      0,
      0,
      1,
      editFocusRequestId: 43,
    );

    expect(calls[0].arguments, {
      'buttonId': 1,
      'isDown': false,
      'editFocusRequestId': 41,
    });
    expect(calls[1].arguments, {
      'x': 0.25,
      'y': 0.75,
      'touchId': 2,
      'isDown': false,
      'screenId': 1,
      'editFocusRequestId': 42,
    });
    expect(calls[2].arguments, {
      'x': 0.5,
      'y': 0.6,
      'isDown': false,
      'hasButton': false,
      'pressure': 0.8,
      'rotation': 0.0,
      'tilt': 0.0,
      'screenId': 1,
      'editFocusRequestId': 43,
    });
  });

  test('performPenHover sends penHover method call', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return null;
      },
    );

    await platform.performPenHover(0.25, 0.75, 2);

    expect(calls, hasLength(1));
    expect(calls.single.method, 'penHover');
    expect(calls.single.arguments, {
      'x': 0.25,
      'y': 0.75,
      'screenId': 2,
    });
  });

  test('performTrackpadScroll preserves fractional deltas', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return null;
      },
    );

    await platform.performTrackpadScroll(
      0.125,
      -0.375,
      phase: TrackpadScrollPhase.changed,
      isMomentum: true,
    );

    expect(calls, hasLength(1));
    expect(calls.single.method, 'trackpadScroll');
    expect(calls.single.arguments, {
      'dx': 0.125,
      'dy': -0.375,
      'phase': 'changed',
      'isMomentum': true,
    });
  });

  test('performTrackpadScroll falls back when native method is missing',
      () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        if (methodCall.method == 'trackpadScroll') {
          throw MissingPluginException();
        }
        return null;
      },
    );

    await platform.performTrackpadScroll(0.125, -0.375);

    expect(calls.map((call) => call.method), [
      'trackpadScroll',
      'mouseScroll',
    ]);
    expect(calls.last.arguments, {
      'dx': 0.125,
      'dy': -0.375,
    });
  });

  test('unlockCursorAndReseed sends normalized window position', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return null;
      },
    );

    await platform.unlockCursorAndReseed(0.25, 0.75);

    expect(calls, hasLength(1));
    expect(calls.single.method, 'unlockCursorAndReseed');
    expect(calls.single.arguments, {'x': 0.25, 'y': 0.75});
  });

  test('unlockCursorAndReseed does not call channel while unlocked', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return null;
      },
    );
    HardwareSimulator.cursorlocked = false;

    await HardwareSimulator.unlockCursorAndReseed(0.25, 0.75);

    expect(calls, isEmpty);
  });

  test('first and last trackpad listeners manage native capture', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return methodCall.method == 'startTrackpadScrollCapture';
      },
    );

    void firstListener(TrackpadScrollEvent _) {}
    void secondListener(TrackpadScrollEvent _) {}
    platform.addTrackpadScroll(firstListener);
    platform.addTrackpadScroll(firstListener);
    platform.addTrackpadScroll(secondListener);
    await Future<void>.delayed(Duration.zero);
    platform.removeTrackpadScroll(firstListener);
    await Future<void>.delayed(Duration.zero);
    expect(calls.map((call) => call.method), ['startTrackpadScrollCapture']);

    platform.removeTrackpadScroll(secondListener);
    await Future<void>.delayed(Duration.zero);

    expect(
      calls.map((call) => call.method),
      ['startTrackpadScrollCapture', 'stopTrackpadScrollCapture'],
    );
  });

  test('decodes native trackpad scroll events', () async {
    TrackpadScrollEvent? received;
    late TrackpadScrollCallback listener;
    listener = (event) {
      received = event;
      platform.removeTrackpadScroll(listener);
    };
    platform.addTrackpadScroll(listener);

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'hardware_simulator',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onTrackpadScroll', <String, dynamic>{
          'x': 125,
          'y': 250.5,
          'dx': 1.25,
          'dy': -4,
          'phase': 'changed',
          'isMomentum': true,
        }),
      ),
      null,
    );

    expect(received, isNotNull);
    expect(received!.x, 125);
    expect(received!.y, 250.5);
    expect(received!.deltaX, 1.25);
    expect(received!.deltaY, -4);
    expect(received!.phase, TrackpadScrollPhase.changed);
    expect(received!.isMomentum, isTrue);
    await Future<void>.delayed(Duration.zero);
  });

  test('Globe probe listeners only manage Dart event delivery', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return true;
      },
    );

    void firstListener() {}
    void secondListener() {}
    platform.addMacOSGlobeKeyProbe(firstListener);
    platform.addMacOSGlobeKeyProbe(firstListener);
    platform.addMacOSGlobeKeyProbe(secondListener);
    await Future<void>.delayed(Duration.zero);

    platform.removeMacOSGlobeKeyProbe(firstListener);
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);

    platform.removeMacOSGlobeKeyProbe(secondListener);
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
  });

  test('Globe probe lifecycle invokes its native methods explicitly', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      calls.add(methodCall);
      return true;
    });

    expect(await platform.startMacOSGlobeKeyProbe(), isTrue);
    expect(await platform.stopMacOSGlobeKeyProbe(), isTrue);
    expect(
      calls.map((call) => call.method),
      ['startMacOSGlobeKeyProbe', 'stopMacOSGlobeKeyProbe'],
    );
  });

  test('Globe probe stop reports whether the controller mapping was restored',
      () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        if (methodCall.method == 'stopMacOSGlobeKeyProbe') return false;
        return null;
      },
    );

    expect(await platform.stopMacOSGlobeKeyProbe(), isFalse);
  });

  test('delivers a payload-free input-source action and allows unsubscribe',
      () async {
    var received = 0;
    late MacOSGlobeKeyProbeCallback listener;
    listener = () {
      received++;
      platform.removeMacOSGlobeKeyProbe(listener);
    };
    platform.addMacOSGlobeKeyProbe(listener);

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'hardware_simulator',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onMacOSGlobeKeyProbe', <String, dynamic>{}),
      ),
      null,
    );

    expect(received, 1);
    await Future<void>.delayed(Duration.zero);
  });

  test('decodes macOS Globe probe event-tap status', () async {
    bool? armed;
    void listener(bool value) {
      armed = value;
      platform.removeMacOSGlobeKeyProbeStatus(listener);
    }

    platform.addMacOSGlobeKeyProbeStatus(listener);

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'hardware_simulator',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onMacOSGlobeKeyProbeStatus', <String, dynamic>{
          'armed': true,
        }),
      ),
      null,
    );

    expect(armed, isTrue);
  });

  test('selectNextMacOSInputSource invokes the semantic native method',
      () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall methodCall) async {
      calls.add(methodCall);
      return true;
    });

    expect(await platform.selectNextMacOSInputSource(), isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.method, 'selectNextMacOSInputSource');
    expect(calls.single.arguments, isNull);
  });

  test('first and last text input listeners manage native capture', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (MethodCall methodCall) async {
        calls.add(methodCall);
        return methodCall.method == 'startTextInputDecisionCapture';
      },
    );

    void firstListener(TextInputDecision _) {}
    void secondListener(TextInputDecision _) {}
    platform.addTextInputDecision(firstListener);
    platform.addTextInputDecision(firstListener);
    platform.addTextInputDecision(secondListener);
    await Future<void>.delayed(Duration.zero);

    platform.removeTextInputDecision(firstListener);
    await Future<void>.delayed(Duration.zero);
    expect(
      calls.map((call) => call.method),
      ['startTextInputDecisionCapture'],
    );

    platform.removeTextInputDecision(secondListener);
    await Future<void>.delayed(Duration.zero);
    expect(
      calls.map((call) => call.method),
      [
        'startTextInputDecisionCapture',
        'stopTextInputDecisionCapture',
      ],
    );
  });

  test('decodes minimal text input decisions', () async {
    TextInputDecision? received;
    late TextInputDecisionCallback listener;
    listener = (decision) {
      received = decision;
      platform.removeTextInputDecision(listener);
    };
    platform.addTextInputDecision(listener);

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'hardware_simulator',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onTextInputDecision', <String, dynamic>{
          'active': true,
          'secure': false,
          'editFocusRequestId': 42,
        }),
      ),
      null,
    );

    expect(received, isNotNull);
    expect(received!.active, isTrue);
    expect(received!.secure, isFalse);
    expect(received!.editFocusRequestId, 42);
    await Future<void>.delayed(Duration.zero);
  });

  test('normalizes unknown and inactive secure state to null', () {
    expect(
      TextInputDecision.fromMap(const {'active': true}).secure,
      isNull,
    );
    expect(
      TextInputDecision.fromMap(
        const {'active': false, 'secure': true},
      ).secure,
      isNull,
    );
  });
}
