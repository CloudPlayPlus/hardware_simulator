import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hardware_simulator/hardware_simulator_method_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('hardware_simulator');
  late MethodChannelHardwareSimulator plugin;
  final calls = <MethodCall>[];

  Future<void> emit(String name, Object data) =>
      messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall(name, data)), null);

  setUp(() {
    plugin = MethodChannelHardwareSimulator();
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getDisplayList':
        case 'getDisplayConfigs':
        case 'getCustomDisplayConfigs':
          return [
            {'displayUid': 42, 'width': 3840}
          ];
        case 'createDisplay':
          return 42;
        case 'performTextInput':
          throw PlatformException(code: 'BAD_ARGS');
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    channel.setMethodCallHandler(null);
  });

  test('relative, absolute and click preserve wire types and order', () async {
    plugin.windowsMappingDiagnostics = true;
    await plugin.performMouseMoveRelative(-2, 0.25, 3);
    await plugin.performMouseMoveAbsl(0.5, 1, 3);
    await plugin.performMouseClick(1, true);
    await plugin.performMouseClick(1, false, editFocusRequestId: 1 << 35);
    await plugin.clearAllPressedEvents();
    expect(calls.map((c) => c.method), [
      'mouseMoveR',
      'mouseMoveA',
      'mousePress',
      'mousePress',
      'clearAllPressedEvents'
    ]);
    expect(calls[0].arguments, {'x': -2.0, 'y': 0.25, 'screenId': 3});
    expect(calls[0].arguments['x'], isA<double>());
    expect(calls[1].arguments['traceMapping'], true);
    expect(calls[1].arguments['screenId'], isA<int>());
    expect(calls[2].arguments, {'buttonId': 1, 'isDown': true});
    expect(calls[3].arguments['editFocusRequestId'], 1 << 35);
    expect(calls.last.arguments, isNull);
  });

  test('listeners can unregister during delivery without skipping peers',
      () async {
    final seen = <String>[];
    void first(double x, double y) {
      seen.add('a');
      plugin.removeCursorMoved(first);
    }

    plugin.addCursorMoved(first);
    plugin.addCursorMoved((x, y) => seen.add('$x/$y'));
    plugin.addCursorWheel((x, y) => seen.add('wheel'));
    await emit('onCursorMoved', {'dx': 1, 'dy': -2.5});
    await emit('onCursorMoved', {'dx': 2.5, 'dy': 0});
    await emit('onCursorScroll', {'dx': 0, 'dy': 1});
    await emit('onCursorMoved', {'dx': '1', 'dy': 0});
    expect(seen, ['a', '1.0/-2.5', '2.5/0.0', 'wheel']);
  });

  test('keyboard, mouse and blocked keys have distinct subscribers', () async {
    final events = <(String, int, bool)>[];
    plugin.addCursorPressed((id, down) => events.add(('mouse', id, down)));
    plugin.addKeyboardPressed((id, down) => events.add(('key', id, down)));
    plugin.addKeyBlocked((id, down) => events.add(('blocked', id, down)));
    await emit('onKeyboardButton', {'buttonId': 1023, 'isDown': true});
    await emit('onCursorButton', {'buttonId': 3, 'isDown': false});
    await emit('onKeyBlocked', {'keyCode': 91, 'isDown': false});
    expect(events,
        [('key', 1023, true), ('mouse', 3, false), ('blocked', 91, false)]);
  });

  test('subscription ids route once and late events are ignored', () async {
    final seen = <int>[];
    plugin.addCursorImageUpdated(
        (m, info, image) => seen.add(image.single), 4, false);
    plugin.addCursorPositionUpdated((m, id, x, y) => seen.add(id), 4);
    plugin.addDisplayCountChangedCallback(seen.add, 4);
    Future<void> send() async {
      await emit('onCursorImageMessage', {
        'callbackID': 4,
        'message': 4,
        'msg_info': 1,
        'cursorImage': Uint8List.fromList([99])
      });
      await emit('onCursorPositionMessage', {
        'callbackID': 4,
        'message': 6,
        'screenId': 7,
        'xPercent': 0,
        'yPercent': 0.75
      });
      await emit('onDisplayCountChanged', {'callbackID': 4, 'displayCount': 2});
      await emit('onDisplayCountChanged', {'callbackID': 9, 'displayCount': 3});
    }

    await send();
    plugin.removeCursorImageUpdated(4);
    plugin.removeCursorPositionUpdated(4);
    plugin.removeDisplayCountChangedCallback(4);
    await send();
    expect(seen, [99, 7, 2]);
    expect(calls.map((c) => c.method), [
      'hookCursorImage',
      'hookCursorPosition',
      'addDisplayCountChangedCallback',
      'unhookCursorImage',
      'unhookCursorPosition',
      'removeDisplayCountChangedCallback'
    ]);
    expect(calls.first.arguments, {'callbackID': 4, 'hookAll': false});
    expect(
        calls.skip(1).map((c) => c.arguments), everyElement({'callbackID': 4}));
  });

  test('display data and config maps preserve ids and optional flags',
      () async {
    expect(await plugin.createDisplay(retainModes: true), 42);
    expect(calls.single.arguments, {'retainModes': true});
    expect((await plugin.getDisplayList()).single.displayUid, 42);
    expect((await plugin.getDisplayConfigs(42)).single['width'], 3840);
    expect(calls.last.arguments, {'displayUid': 42});
    expect((await plugin.getCustomDisplayConfigs()).single['width'], 3840);
  });

  test('native errors propagate without reissuing input', () async {
    await expectLater(
        plugin.performTextInput('中'),
        throwsA(isA<PlatformException>()
            .having((e) => e.code, 'code', 'BAD_ARGS')));
    expect(calls.single.arguments, {'text': '中'});
  });

  test('absent native capture returns defaults after legacy fallback',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      throw MissingPluginException();
    });
    expect(await plugin.startTextInputDecisionCapture(), isFalse);
    await plugin.stopTextInputDecisionCapture();
    expect(await plugin.startTrackpadScrollCapture(), isFalse);
    await plugin.stopTrackpadScrollCapture();
    expect(await plugin.startMacOSGlobeKeyProbe(), isFalse);
    expect(await plugin.stopMacOSGlobeKeyProbe(), isTrue);
    expect(calls.map((c) => c.method), [
      'startTextInputDecisionCapture',
      'startWindowsTextInputDecisionCapture',
      'stopTextInputDecisionCapture',
      'stopWindowsTextInputDecisionCapture',
      'startTrackpadScrollCapture',
      'stopTrackpadScrollCapture',
      'startMacOSGlobeKeyProbe',
      'stopMacOSGlobeKeyProbe'
    ]);
  });

  test('iPhone connection and hover events stop after cancellation', () async {
    final states = <(bool, bool, double?, double?)>[];
    final subscription = plugin.iPhoneMouseChanges.listen((e) {
      states.add((e.available, e.assistive, e.position?.dx, e.position?.dy));
    });
    await emit('onIPhoneMouseChanged', {'available': true, 'assistive': false});
    await emit('onIPhoneMousePosition', {'x': 1, 'y': 2.5});
    await emit(
        'onIPhoneMouseChanged', {'available': false, 'assistive': false});
    await subscription.cancel();
    await emit('onIPhoneMousePosition', {'x': 9, 'y': 9});
    expect(states, [
      (true, false, null, null),
      (true, true, 1.0, 2.5),
      (false, false, null, null)
    ]);
  });

  test('shortcut heartbeat preserves owner and challenge through ack',
      () async {
    final events = <Map<String, dynamic>>[];
    final subscription = plugin.macOSSystemShortcutEvents.listen(events.add);
    const heartbeat = {'owner': 'viewer', 'kind': 'heartbeat', 'challenge': 17};
    await emit('onMacOSSystemShortcut', heartbeat);
    expect(events.single, heartbeat);
    await plugin.acknowledgeMacOSSystemShortcutCapture('viewer', 17);
    expect(calls.single.method, 'acknowledgeMacOSSystemShortcutCapture');
    expect(calls.single.arguments, {'owner': 'viewer', 'challenge': 17});
    await subscription.cancel();
  });
}
