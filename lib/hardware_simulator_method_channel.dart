import 'dart:io' /* if (dart.library.js) 'dart:html'*/;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'dart:async';

import 'hardware_simulator_platform_interface.dart';
import 'display_data.dart';

/// An implementation of [HardwareSimulatorPlatform] that uses method channels.
class MethodChannelHardwareSimulator extends HardwareSimulatorPlatform {
  /// The method channel used to interact with the native platform.
  @visibleForTesting
  final methodChannel = const MethodChannel('hardware_simulator');
  bool isinitialized = false;
  @override
  Future<void> acknowledgeMacOSSystemShortcutCapture(
      String owner, int challenge) async {
    await methodChannel.invokeMethod<void>(
        'acknowledgeMacOSSystemShortcutCapture',
        {'owner': owner, 'challenge': challenge});
  }

  final _systemShortcutEvents =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  @override
  Stream<Map<String, dynamic>> get macOSSystemShortcutEvents {
    if (!isinitialized) init();
    return _systemShortcutEvents.stream;
  }

  @override
  Future<bool> setMacOSSystemShortcutCapture(String owner, bool enabled) async {
    if (!isinitialized) init();
    return await methodChannel.invokeMethod<bool>(
          'setMacOSSystemShortcutCapture',
          {'owner': owner, 'enabled': enabled},
        ) ??
        false;
  }

  final _rumbleEvents =
      StreamController<GamepadRumbleEvent>.broadcast(sync: true);
  @override
  Stream<GamepadRumbleEvent> get gamepadRumbleEvents => _rumbleEvents.stream;
  @override
  Future<void> subscribeGamepadRumble(int id, int token) async {
    if (Platform.isLinux) return;
    if (!isinitialized) init();
    await methodChannel.invokeMethod<void>(
        'subscribeGamepadRumble', {'id': id, 'token': token});
  }

  final _pointerCaptureChanges = StreamController<bool>.broadcast(sync: true);
  int _linuxCaptureGeneration = 0;
  bool _linuxCaptureRequested = false;
  bool _linuxCaptureConfirmed = false;

  @override
  Stream<bool> get pointerCaptureChanges {
    if (!isinitialized) init();
    return _pointerCaptureChanges.stream;
  }

  final _iPhoneMouseChanges =
      StreamController<IPhoneMouseEvent>.broadcast(sync: true);

  @override
  Stream<IPhoneMouseEvent> get iPhoneMouseChanges {
    if (!isinitialized) init();
    return _iPhoneMouseChanges.stream;
  }

  void _handleLinuxPointerEvent(MethodCall call) {
    final args = call.arguments;
    if (args is! Map ||
        !_linuxCaptureRequested ||
        args['generation'] != _linuxCaptureGeneration) {
      return;
    }
    if (call.method == 'onLinuxPointerCapture' && args['locked'] is bool) {
      _linuxCaptureConfirmed = args['locked'] == true;
      _pointerCaptureChanges.add(_linuxCaptureConfirmed);
    } else if (call.method == 'onLinuxPointerMotion' &&
        _linuxCaptureConfirmed &&
        args['dx'] is num &&
        args['dy'] is num) {
      for (final callback
          in List<CursorMovedCallback>.of(cursorMovedCallbacks)) {
        callback(
            (args['dx'] as num).toDouble(), (args['dy'] as num).toDouble());
      }
    }
  }

  void init() {
    methodChannel.setMethodCallHandler((call) async {
      if (call.method == 'onLinuxPointerCapture' ||
          call.method == 'onLinuxPointerMotion') {
        _handleLinuxPointerEvent(call);
      } else if (call.method == 'onIPhoneMouseChanged') {
        if (call.arguments
            case {'available': bool available, 'assistive': bool assistive}) {
          _iPhoneMouseChanges.add(
              (available: available, assistive: assistive, position: null));
        }
      } else if (call.method == 'onIPhoneMousePosition') {
        if (call.arguments case {'x': num x, 'y': num y}) {
          _iPhoneMouseChanges.add((
            available: true,
            assistive: true,
            position: Offset(x.toDouble(), y.toDouble())
          ));
        }
      } else if (call.method == 'onMacOSSystemShortcut') {
        final arguments = call.arguments;
        if (arguments is Map) {
          _systemShortcutEvents.add(Map<String, dynamic>.from(arguments));
        }
      } else if (call.method == "onGamepadRumble") {
        final args = call.arguments;
        if (args is Map &&
            args['id'] is int &&
            args['token'] is int &&
            args['low'] is int &&
            args['high'] is int) {
          _rumbleEvents.add(GamepadRumbleEvent(args['id'] as int,
              args['token'] as int, args['low'] as int, args['high'] as int));
        }
      } else if (call.method == "onCursorMoved") {
        for (var callback in cursorMovedCallbacks) {
          callback(call.arguments['dx'], call.arguments['dy']);
        }
      } else if (call.method == "onCursorButton") {
        for (var callback in cursorPressedCallbacks) {
          callback(call.arguments['buttonId'], call.arguments['isDown']);
        }
      }
      // used only when locked cursor and using keyboard for android.
      else if (call.method == "onKeyboardButton") {
        for (var callback in keyBoardPressedCallbacks) {
          callback(call.arguments['buttonId'], call.arguments['isDown']);
        }
      } else if (call.method == "onCursorScroll") {
        for (var callback in cursorWheelCallbacks) {
          callback(call.arguments['dx'], call.arguments['dy']);
        }
      } else if (call.method == "onTrackpadScroll") {
        final arguments = call.arguments;
        if (arguments is Map) {
          final event = TrackpadScrollEvent(
            x: _asDouble(arguments['x']),
            y: _asDouble(arguments['y']),
            deltaX: _asDouble(arguments['dx']),
            deltaY: _asDouble(arguments['dy']),
            phase: _trackpadScrollPhase(arguments['phase']),
            isMomentum: arguments['isMomentum'] == true,
          );
          for (final callback in List<TrackpadScrollCallback>.of(
            trackpadScrollCallbacks,
          )) {
            callback(event);
          }
        }
      } else if (call.method == "onMacOSGlobeKeyProbe") {
        final arguments = call.arguments;
        if (arguments is Map) {
          for (final callback in List<MacOSGlobeKeyProbeCallback>.of(
            macOSGlobeKeyProbeCallbacks,
          )) {
            callback();
          }
        }
      } else if (call.method == "onMacOSGlobeKeyProbeStatus") {
        final arguments = call.arguments;
        if (arguments is Map) {
          final armed = arguments['armed'] == true;
          for (final callback in List<MacOSGlobeKeyProbeStatusCallback>.of(
            macOSGlobeKeyProbeStatusCallbacks,
          )) {
            callback(armed);
          }
        }
      } else if (call.method == "onTextInputDecision" ||
          call.method == "onWindowsTextInputDecision") {
        final arguments = call.arguments;
        if (arguments is Map) {
          final decision = TextInputDecision.fromMap(arguments);
          for (final callback in List<TextInputDecisionCallback>.of(
            textInputDecisionCallbacks,
          )) {
            callback(decision);
          }
        }
      } else if (call.method == "onCursorImageMessage") {
        int callbackID = call.arguments['callbackID'];
        if (cursorImageCallbacks.containsKey(callbackID)) {
          cursorImageCallbacks[callbackID]!(call.arguments['message'],
              call.arguments['msg_info'], call.arguments['cursorImage']);
        }
      } else if (call.method == "onCursorPositionMessage") {
        int callbackID = call.arguments['callbackID'];
        if (cursorPositionCallbacks.containsKey(callbackID)) {
          // Directly get double values from arguments
          double xPercent = call.arguments['xPercent'];
          double yPercent = call.arguments['yPercent'];

          cursorPositionCallbacks[callbackID]!(call.arguments['message'],
              call.arguments['screenId'], xPercent, yPercent);
        }
      } else if (call.method == "onKeyBlocked") {
        int keyCode = call.arguments['keyCode'];
        bool isDown = call.arguments['isDown'];
        for (var callback in keyBlockedCallbacks) {
          callback(keyCode, isDown);
        }
      } else if (call.method == "onDisplayCountChanged") {
        int callbackID = call.arguments['callbackID'];
        if (displayCountCallbacks.containsKey(callbackID)) {
          displayCountCallbacks[callbackID]!(call.arguments['displayCount']);
        }
      }
      return null;
    });
    isinitialized = true;
  }

  @override
  Future<String?> getPlatformVersion() async {
    final version =
        await methodChannel.invokeMethod<String>('getPlatformVersion');
    return version;
  }

  @override
  Future<Map<String, bool>> checkMacOSPermissions() async {
    final res = await methodChannel.invokeMethod('checkMacOSPermissions');
    if (res is Map) {
      return res.map((k, v) => MapEntry(k.toString(), v == true));
    }
    return const <String, bool>{};
  }

  @override
  Future<bool> requestMacOSPermission(String type) async {
    final res = await methodChannel
        .invokeMethod('requestMacOSPermission', {'type': type});
    return res == true;
  }

  @override
  Future<void> openMacOSPrivacySettings(String section) async {
    await methodChannel
        .invokeMethod('openMacOSPrivacySettings', {'section': section});
  }

  @override
  Future<bool?> getIsMouseConnected() {
    return methodChannel.invokeMethod<bool>('isMouseConnected');
  }

  @override
  Future<void> lockCursor() => _lockCursor(0);

  @override
  Future<void> lockCursorWithRelativeSender(int handle) => _lockCursor(handle);

  Future<void> _lockCursor(int handle) async {
    if (!isinitialized) init();
    if (defaultTargetPlatform == TargetPlatform.linux) {
      final generation = ++_linuxCaptureGeneration;
      final wasConfirmed = _linuxCaptureConfirmed;
      _linuxCaptureRequested = true;
      _linuxCaptureConfirmed = false;
      try {
        await methodChannel.invokeMethod<void>('lockCursor', {
          'generation': generation,
          if (handle != 0) 'relativeSender': handle
        });
      } catch (_) {
        if (generation == _linuxCaptureGeneration) {
          _linuxCaptureRequested = false;
          _linuxCaptureConfirmed = false;
          if (wasConfirmed) _pointerCaptureChanges.add(false);
        }
        rethrow;
      }
      return;
    }
    if (handle != 0) {
      throw UnsupportedError('Native relative cursor sender is not supported');
    }
    await methodChannel.invokeMethod('lockCursor');
  }

  @override
  Future<void> unlockCursor() async {
    if (defaultTargetPlatform == TargetPlatform.linux) {
      await _unlockLinuxCursor('unlockCursor');
      return;
    }
    await methodChannel.invokeMethod('unlockCursor');
  }

  Future<void> _unlockLinuxCursor(String method,
      [Map<String, double> position = const {}]) async {
    final generation = _linuxCaptureGeneration++;
    final wasConfirmed = _linuxCaptureConfirmed;
    _linuxCaptureRequested = false;
    _linuxCaptureConfirmed = false;
    await methodChannel
        .invokeMethod<void>(method, {'generation': generation, ...position});
    // 原生旧 generation 通知已被过滤；只为未被新请求替代的释放发布状态。
    if (wasConfirmed && _linuxCaptureGeneration == generation + 1) {
      _pointerCaptureChanges.add(false);
    }
  }

  @override
  Future<void> unlockCursorAndReseed(
    double windowXPercent,
    double windowYPercent,
  ) async {
    if (defaultTargetPlatform == TargetPlatform.linux) {
      return _unlockLinuxCursor('unlockCursorAndReseed', {
        'x': windowXPercent,
        'y': windowYPercent,
      });
    }
    await methodChannel.invokeMethod('unlockCursorAndReseed', {
      'x': windowXPercent,
      'y': windowYPercent,
    });
  }

  @override
  Future<int?> getMonitorCount() async {
    if (kIsWeb || Platform.isAndroid || Platform.isIOS) {
      return 1;
    }
    final count = await methodChannel.invokeMethod('getMonitorCount');
    return count;
  }

  @override
  Future<bool> registerService() async {
    if (!Platform.isWindows) {
      return false;
    }
    bool result = await methodChannel.invokeMethod('registerService');
    return result;
  }

  @override
  Future<void> setDesktopServiceAvailable(bool available) async {
    if (!Platform.isWindows) {
      return;
    }
    await methodChannel.invokeMethod('setDesktopServiceAvailable', {
      'available': available,
    });
  }

  @override
  Future<void> unregisterService() async {
    if (!Platform.isWindows) {
      return;
    }
    await methodChannel.invokeMethod('unregisterService');
  }

  @override
  Future<bool> isRunningAsSystem() async {
    if (!Platform.isWindows) {
      return true;
    }
    final result = await methodChannel.invokeMethod<bool>('isRunningAsSystem');
    return result!;
  }

  @override
  Future<void> showNotification(String content) async {
    if (!Platform.isWindows) {
      return;
    }
    methodChannel.invokeMethod('showNotification', {
      'content': content,
    });
  }

  final List<CursorMovedCallback> cursorMovedCallbacks = [];

  @override
  void addCursorMoved(CursorMovedCallback callback) {
    if (!isinitialized) init();
    cursorMovedCallbacks.add(callback);
  }

  @override
  void removeCursorMoved(CursorMovedCallback callback) {
    cursorMovedCallbacks.remove(callback);
  }

  final List<CursorPressedCallback> cursorPressedCallbacks = [];

  @override
  void addCursorPressed(CursorPressedCallback callback) {
    if (!isinitialized) init();
    cursorPressedCallbacks.add(callback);
  }

  @override
  void removeCursorPressed(CursorPressedCallback callback) {
    cursorPressedCallbacks.remove(callback);
  }

  final List<KeyboardPressedCallback> keyBoardPressedCallbacks = [];

  @override
  void addKeyboardPressed(KeyboardPressedCallback callback) {
    if (!isinitialized) init();
    keyBoardPressedCallbacks.add(callback);
  }

  @override
  void removeKeyboardPressed(KeyboardPressedCallback callback) {
    keyBoardPressedCallbacks.remove(callback);
  }

  final List<KeyBlockedCallback> keyBlockedCallbacks = [];

  @override
  void addKeyBlocked(KeyBlockedCallback callback) {
    if (!isinitialized) init();
    keyBlockedCallbacks.add(callback);
  }

  @override
  void removeKeyBlocked(KeyBlockedCallback callback) {
    keyBlockedCallbacks.remove(callback);
  }

  final List<CursorWheelCallback> cursorWheelCallbacks = [];

  @override
  void addCursorWheel(CursorWheelCallback callback) {
    if (!isinitialized) init();
    cursorWheelCallbacks.add(callback);
  }

  @override
  void removeCursorWheel(CursorWheelCallback callback) {
    cursorWheelCallbacks.remove(callback);
  }

  final List<TrackpadScrollCallback> trackpadScrollCallbacks = [];

  @override
  void addTrackpadScroll(TrackpadScrollCallback callback) {
    if (!isinitialized) init();
    if (trackpadScrollCallbacks.contains(callback)) return;
    final shouldStartCapture = trackpadScrollCallbacks.isEmpty;
    trackpadScrollCallbacks.add(callback);
    if (shouldStartCapture) {
      unawaited(startTrackpadScrollCapture());
    }
  }

  @override
  void removeTrackpadScroll(TrackpadScrollCallback callback) {
    final removed = trackpadScrollCallbacks.remove(callback);
    if (removed && trackpadScrollCallbacks.isEmpty) {
      unawaited(stopTrackpadScrollCapture());
    }
  }

  @override
  Future<bool> startTrackpadScrollCapture() async {
    try {
      final supported = await methodChannel
          .invokeMethod<Object?>('startTrackpadScrollCapture');
      return supported == true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> stopTrackpadScrollCapture() async {
    try {
      await methodChannel.invokeMethod<void>('stopTrackpadScrollCapture');
    } on MissingPluginException {
      return;
    }
  }

  final List<MacOSGlobeKeyProbeCallback> macOSGlobeKeyProbeCallbacks = [];

  @override
  void addMacOSGlobeKeyProbe(MacOSGlobeKeyProbeCallback callback) {
    if (!isinitialized) init();
    if (macOSGlobeKeyProbeCallbacks.contains(callback)) return;
    macOSGlobeKeyProbeCallbacks.add(callback);
  }

  @override
  void removeMacOSGlobeKeyProbe(MacOSGlobeKeyProbeCallback callback) {
    macOSGlobeKeyProbeCallbacks.remove(callback);
  }

  final List<MacOSGlobeKeyProbeStatusCallback>
      macOSGlobeKeyProbeStatusCallbacks = [];

  @override
  void addMacOSGlobeKeyProbeStatus(
    MacOSGlobeKeyProbeStatusCallback callback,
  ) {
    if (!isinitialized) init();
    if (!macOSGlobeKeyProbeStatusCallbacks.contains(callback)) {
      macOSGlobeKeyProbeStatusCallbacks.add(callback);
    }
  }

  @override
  void removeMacOSGlobeKeyProbeStatus(
    MacOSGlobeKeyProbeStatusCallback callback,
  ) {
    macOSGlobeKeyProbeStatusCallbacks.remove(callback);
  }

  @override
  Future<bool> startMacOSGlobeKeyProbe() async {
    try {
      final supported =
          await methodChannel.invokeMethod<Object?>('startMacOSGlobeKeyProbe');
      return supported == true;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> stopMacOSGlobeKeyProbe() async {
    try {
      final restored = await methodChannel.invokeMethod<Object?>(
        'stopMacOSGlobeKeyProbe',
      );
      return restored == true;
    } on MissingPluginException {
      return true;
    }
  }

  @override
  Future<bool> selectNextMacOSInputSource() async {
    try {
      final selected = await methodChannel.invokeMethod<Object?>(
        'selectNextMacOSInputSource',
      );
      return selected == true;
    } on MissingPluginException {
      return false;
    }
  }

  final List<TextInputDecisionCallback> textInputDecisionCallbacks = [];

  @override
  void addTextInputDecision(TextInputDecisionCallback callback) {
    if (!isinitialized) init();
    if (textInputDecisionCallbacks.contains(callback)) return;
    final shouldStartCapture = textInputDecisionCallbacks.isEmpty;
    textInputDecisionCallbacks.add(callback);
    if (shouldStartCapture) {
      unawaited(startTextInputDecisionCapture());
    }
  }

  @override
  void removeTextInputDecision(
    TextInputDecisionCallback callback,
  ) {
    final removed = textInputDecisionCallbacks.remove(callback);
    if (removed && textInputDecisionCallbacks.isEmpty) {
      unawaited(stopTextInputDecisionCapture());
    }
  }

  @override
  Future<bool> startTextInputDecisionCapture() async {
    try {
      final supported = await methodChannel
          .invokeMethod<Object?>('startTextInputDecisionCapture');
      return supported == true;
    } on MissingPluginException {
      try {
        final supported = await methodChannel.invokeMethod<Object?>(
          'startWindowsTextInputDecisionCapture',
        );
        return supported == true;
      } on MissingPluginException {
        return false;
      }
    }
  }

  @override
  Future<void> stopTextInputDecisionCapture() async {
    try {
      await methodChannel.invokeMethod<void>('stopTextInputDecisionCapture');
    } on MissingPluginException {
      try {
        await methodChannel.invokeMethod<void>(
          'stopWindowsTextInputDecisionCapture',
        );
      } on MissingPluginException {
        return;
      }
    }
  }

  final Map<int, CursorImageUpdatedCallback> cursorImageCallbacks = {};
  final Map<int, CursorPositionUpdatedCallback> cursorPositionCallbacks = {};
  final Map<int, DisplayCountChangedCallback> displayCountCallbacks = {};

  @override
  void addCursorImageUpdated(
      CursorImageUpdatedCallback callback, int callbackId, bool hookAll) {
    if (kIsWeb || Platform.isIOS || Platform.isAndroid) {
      return;
    }
    if (!isinitialized) init();
    cursorImageCallbacks[callbackId] = callback;
    methodChannel.invokeMethod('hookCursorImage', {
      'callbackID': callbackId,
      'hookAll': hookAll,
    });
  }

  @override
  void removeCursorImageUpdated(int callbackId) {
    if (cursorImageCallbacks.containsKey(callbackId)) {
      cursorImageCallbacks.remove(callbackId);
    }
    methodChannel.invokeMethod('unhookCursorImage', {
      'callbackID': callbackId,
    });
  }

  @override
  void addCursorPositionUpdated(
      CursorPositionUpdatedCallback callback, int callbackId) {
    if (kIsWeb || Platform.isIOS || Platform.isAndroid) {
      return;
    }
    if (!isinitialized) init();
    cursorPositionCallbacks[callbackId] = callback;
    methodChannel.invokeMethod('hookCursorPosition', {
      'callbackID': callbackId,
    });
  }

  @override
  void removeCursorPositionUpdated(int callbackId) {
    if (cursorPositionCallbacks.containsKey(callbackId)) {
      cursorPositionCallbacks.remove(callbackId);
    }
    methodChannel.invokeMethod('unhookCursorPosition', {
      'callbackID': callbackId,
    });
  }

  @override
  void addDisplayCountChangedCallback(
      DisplayCountChangedCallback callback, int callbackId) {
    if (kIsWeb || Platform.isIOS || Platform.isAndroid) {
      return;
    }
    if (!isinitialized) init();
    if (displayCountCallbacks.containsKey(callbackId)) {
      displayCountCallbacks.remove(callbackId);
    }
    displayCountCallbacks[callbackId] = callback;
    methodChannel.invokeMethod('addDisplayCountChangedCallback', {
      'callbackID': callbackId,
    });
  }

  @override
  void removeDisplayCountChangedCallback(int callbackId) {
    if (displayCountCallbacks.containsKey(callbackId)) {
      displayCountCallbacks.remove(callbackId);
    }
    methodChannel.invokeMethod('removeDisplayCountChangedCallback', {
      'callbackID': callbackId,
    });
  }

  @override
  Future<void> performKeyEvent(int keyCode, bool isDown) async {
    await methodChannel.invokeMethod('KeyPress', {
      'code': keyCode,
      'isDown': isDown,
    });
  }

  @override
  Future<Map<String, dynamic>> getLinuxTextInputSetup() async =>
      Map<String, dynamic>.from(await methodChannel
              .invokeMapMethod<String, dynamic>('getLinuxTextInputSetup') ??
          {});

  @override
  Future<bool> setLinuxTextInputSetup(String expected, String value) async =>
      await methodChannel.invokeMethod<bool>(
          'setLinuxTextInputSetup', {'expected': expected, 'value': value}) ??
      false;

  @override
  Future<bool> isLinuxEditFocusAvailable() async =>
      await methodChannel.invokeMethod<bool>('isLinuxEditFocusAvailable') ??
      false;

  @override
  Future<bool> isLinuxTextInputAvailable() async =>
      await methodChannel.invokeMethod<bool>('isLinuxTextInputAvailable') ??
      false;

  @override
  Future<int> prepareLinuxTextInput() async =>
      await methodChannel.invokeMethod<int>('prepareLinuxTextInput') ?? 0;

  @override
  Future<void> finishLinuxTextInput(
      int token, int backspaces, String text) async {
    await methodChannel.invokeMethod<void>('finishLinuxTextInput', {
      'token': token,
      'backspaces': backspaces,
      'text': text,
    });
  }

  @override
  Future<void> performTextInput(String text) async {
    await methodChannel.invokeMethod('performTextInput', {'text': text});
  }

  // Relative mouse movement.
  @override
  Future<void> performMouseMoveRelative(
      double deltax, double deltay, int screenId) async {
    await methodChannel.invokeMethod('mouseMoveR', {
      'x': deltax,
      'y': deltay,
      'screenId': screenId,
    });
  }

  // Absolute mouse movement. x, y is the percentage of the screen ranged from 0 - 1.
  @override
  Future<void> performMouseMoveAbsl(
      double percentx, double percenty, int screenId) async {
    await methodChannel.invokeMethod('mouseMoveA', {
      if (windowsMappingDiagnostics) 'traceMapping': true,
      'x': percentx,
      'y': percenty,
      'screenId': screenId,
    });
  }

  @override
  Future<void> performMouseMoveToWindowPosition(
      double percentx, double percenty) async {
    await methodChannel.invokeMethod('mouseMoveToWindowPosition', {
      'x': percentx,
      'y': percenty,
    });
  }

  @override
  Future<void> performMouseClick(
    int buttonId,
    bool isDown, {
    int? editFocusRequestId,
  }) async {
    await methodChannel.invokeMethod('mousePress', {
      'buttonId': buttonId,
      'isDown': isDown,
      if (editFocusRequestId != null) 'editFocusRequestId': editFocusRequestId,
    });
  }

  @override
  Future<void> performMouseScroll(double dx, double dy) async {
    await methodChannel.invokeMethod('mouseScroll', {
      'dx': dx,
      'dy': dy,
    });
  }

  @override
  Future<void> performTrackpadScroll(
    double dx,
    double dy, {
    TrackpadScrollPhase phase = TrackpadScrollPhase.none,
    bool isMomentum = false,
  }) async {
    try {
      await methodChannel.invokeMethod('trackpadScroll', {
        'dx': dx,
        'dy': dy,
        'phase': phase.name,
        'isMomentum': isMomentum,
      });
    } on MissingPluginException {
      await performMouseScroll(dx, dy);
    }
  }

  static double _asDouble(Object? value) {
    return value is num ? value.toDouble() : 0;
  }

  static TrackpadScrollPhase _trackpadScrollPhase(Object? value) {
    return switch (value) {
      'mayBegin' => TrackpadScrollPhase.mayBegin,
      'began' => TrackpadScrollPhase.began,
      'changed' => TrackpadScrollPhase.changed,
      'stationary' => TrackpadScrollPhase.stationary,
      'ended' => TrackpadScrollPhase.ended,
      'cancelled' => TrackpadScrollPhase.cancelled,
      _ => TrackpadScrollPhase.none,
    };
  }

  /// 仅 macOS 27+：为会话准备绑定指定 CGDirectDisplayID 的虚拟触屏。
  @override
  Future<bool> prepareMacOSNativeTouch(String owner, int screenId) async =>
      await methodChannel.invokeMethod<bool>(
          'prepareMacOSNativeTouch', {'owner': owner, 'screenId': screenId}) ??
      false;

  @override
  Future<bool> sendMacOSNativeTouch(
    String owner, {
    required int screenId,
    required int touchId,
    required double x,
    required double y,
    required String phase,
  }) async =>
      await methodChannel.invokeMethod<bool>('sendMacOSNativeTouch', {
        'owner': owner,
        'screenId': screenId,
        'touchId': touchId,
        'x': x,
        'y': y,
        'phase': phase
      }) ??
      false;

  @override
  Future<void> resetMacOSNativeTouch(String owner,
      {bool dispose = false}) async {
    await methodChannel.invokeMethod<void>(
        'resetMacOSNativeTouch', {'owner': owner, 'dispose': dispose});
  }

  @override
  Future<void> performTouchEvent(
    double x,
    double y,
    int touchId,
    bool isDown,
    int screenId, {
    int? editFocusRequestId,
  }) async {
    await methodChannel.invokeMethod('touchEvent', {
      'x': x,
      'y': y,
      'touchId': touchId,
      'isDown': isDown,
      'screenId': screenId,
      if (editFocusRequestId != null) 'editFocusRequestId': editFocusRequestId,
    });
  }

  @override
  Future<void> performTouchMove(
      double x, double y, int touchId, int screenId) async {
    await methodChannel.invokeMethod('touchMove', {
      'x': x,
      'y': y,
      'touchId': touchId,
      'screenId': screenId,
    });
  }

  @override
  Future<void> performPenEvent(
    double x,
    double y,
    bool isDown,
    bool hasButton,
    double pressure,
    double rotation,
    double tilt,
    int screenId, {
    int? editFocusRequestId,
  }) async {
    await methodChannel.invokeMethod('penEvent', {
      'x': x,
      'y': y,
      'isDown': isDown,
      'hasButton': hasButton,
      'pressure': pressure,
      'rotation': rotation,
      'tilt': tilt,
      'screenId': screenId,
      if (editFocusRequestId != null) 'editFocusRequestId': editFocusRequestId,
    });
  }

  @override
  Future<void> performPenMove(double x, double y, bool hasButton,
      double pressure, double rotation, double tilt, int screenId) async {
    await methodChannel.invokeMethod('penMove', {
      'x': x,
      'y': y,
      'hasButton': hasButton,
      'pressure': pressure,
      'rotation': rotation,
      'tilt': tilt,
      'screenId': screenId,
    });
  }

  @override
  Future<void> performPenHover(double x, double y, int screenId) async {
    await methodChannel.invokeMethod('penHover', {
      'x': x,
      'y': y,
      'screenId': screenId,
    });
  }

  @override
  Future<int> createGameController() async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS)
      return -1;
    final gamepadId =
        await methodChannel.invokeMethod<int>('createGameController');
    return gamepadId!;
  }

  @override
  Future<void> removeGameController(int controllerId) async {
    final removed =
        await methodChannel.invokeMethod<int>('removeGameController', {
      'id': controllerId,
    });
    if (removed != 1) {
      throw PlatformException(
        code: 'gamepad_remove_failed',
        message: 'Unable to remove virtual gamepad $controllerId',
      );
    }
  }

  @override
  Future<void> doControllerAction(int controllerId, String action) async {
    await methodChannel.invokeMethod(
      'doControlAction',
      <String, dynamic>{'id': controllerId, 'action': action},
    );
  }

  @override
  Future<bool> ensureConsoleForDisplay() async {
    return await methodChannel.invokeMethod('ensureConsoleForDisplay') ?? false;
  }

  @override
  Future<bool> recoverFailedParsecVdd() async =>
      await methodChannel.invokeMethod<bool>('recoverFailedParsecVdd') ?? false;

  @override
  Future<bool> initParsecVdd() async {
    return await methodChannel.invokeMethod('initParsecVdd');
  }

  @override
  Future<int> createDisplay({
    bool exclusive = false,
    bool retainModes = false,
    List<Map<String, dynamic>>? configs,
  }) async {
    return await methodChannel.invokeMethod('createDisplay', {
      if (retainModes) 'retainModes': true,
      if (exclusive) 'exclusive': true,
      if (configs != null) 'configs': configs,
    });
  }

  @override
  Future<bool> finishWindowsExclusive(int uid) async =>
      await methodChannel
          .invokeMethod<bool>('finishWindowsExclusive', {'displayUid': uid}) ??
      false;

  @override
  Future<bool> removeDisplay(int displayUid) async {
    return await methodChannel.invokeMethod('removeDisplay', {
      'displayUid': displayUid,
    });
  }

  @override
  Future<int> getAllDisplays() async {
    return await methodChannel.invokeMethod('getAllDisplays');
  }

  @override
  Future<List<DisplayData>> getDisplayList() async {
    final result = await methodChannel.invokeMethod('getDisplayList');
    if (result == null) return [];

    final List<dynamic> dynamicList = List<dynamic>.from(result);
    final List<Map<String, dynamic>> mapList = dynamicList.map((item) {
      return Map<String, dynamic>.from(item as Map);
    }).toList();

    return mapList.map((map) => DisplayData.fromMap(map)).toList();
  }

  @override
  Future<bool> changeDisplaySettings(
      int displayUid, int width, int height, int refreshRate,
      {int? bitDepth}) async {
    final Map<String, dynamic> arguments = {
      'displayUid': displayUid,
      'width': width,
      'height': height,
      'refreshRate': refreshRate,
    };

    if (bitDepth != null) {
      arguments['bitDepth'] = bitDepth;
    }

    return await methodChannel.invokeMethod('changeDisplaySettings', arguments);
  }

  @override
  Future<List<Map<String, dynamic>>> getDisplayConfigs(int displayUid) async {
    final result = await methodChannel.invokeMethod('getDisplayConfigs', {
      'displayUid': displayUid,
    });

    return List<Map<String, dynamic>>.from(
        result.map((item) => Map<String, dynamic>.from(item)));
  }

  @override
  Future<List<Map<String, dynamic>>> getCustomDisplayConfigs() async {
    final result = await methodChannel.invokeMethod('getCustomDisplayConfigs');

    return List<Map<String, dynamic>>.from(
        result.map((item) => Map<String, dynamic>.from(item)));
  }

  @override
  Future<bool> setCustomDisplayConfigs(
      List<Map<String, dynamic>> configs) async {
    return await methodChannel.invokeMethod('setCustomDisplayConfigs', {
      'configs': configs,
    });
  }

  @override
  Future<bool> setDisplayOrientation(int displayUid, int orientation) async {
    return await methodChannel.invokeMethod('setDisplayOrientation', {
      'displayUid': displayUid,
      'orientation': orientation,
    });
  }

  @override
  Future<int> getDisplayOrientation(int displayUid) async {
    return await methodChannel.invokeMethod('getDisplayOrientation', {
      'displayUid': displayUid,
    });
  }

  @override
  Future<bool> setMultiDisplayMode(int mode, int primaryDisplayId) async {
    return await methodChannel.invokeMethod('setMultiDisplayMode', {
      'mode': mode,
      'primaryDisplayId': primaryDisplayId,
    });
  }

  @override
  Future<int> getCurrentMultiDisplayMode() async {
    return await methodChannel.invokeMethod('getCurrentMultiDisplayMode');
  }

  @override
  Future<bool> verifyExclusiveTarget(int uid) async =>
      await methodChannel
          .invokeMethod<bool>('verifyExclusiveTarget', {'displayUid': uid}) ??
      false;

  @override
  Future<bool> setPrimaryDisplayOnly(int displayUid) async {
    return await methodChannel.invokeMethod('setPrimaryDisplayOnly', {
      'displayUid': displayUid,
    });
  }

  @override
  Future<bool> restoreDisplayConfiguration() async {
    return await methodChannel.invokeMethod('restoreDisplayConfiguration');
  }

  @override
  Future<bool> retainDisplayForHandoff(Map<String, dynamic> data) async =>
      await methodChannel.invokeMethod<bool>('retainDisplayForHandoff', data) ??
      false;

  @override
  Future<Map<String, dynamic>?> recoverDisplayHandoff() =>
      methodChannel.invokeMapMethod<String, dynamic>('recoverDisplayHandoff');

  @override
  Future<bool> hasPendingConfiguration() async {
    return await methodChannel.invokeMethod('hasPendingConfiguration');
  }

  @override
  Future<String?> getLastDisplayError() async {
    return await methodChannel.invokeMethod<String>('getLastDisplayError');
  }

  @override
  Future<bool> putImmersiveModeEnabled(bool enabled) async {
    return await methodChannel.invokeMethod('putImmersiveModeEnabled', {
      'enabled': enabled,
    });
  }

  @override
  Future<void> setDragWindowContents(bool enabled) async {
    await methodChannel.invokeMethod('setDragWindowContents', {
      'enabled': enabled,
    });
  }

  @override
  Future<void> clearAllPressedEvents() async {
    await methodChannel.invokeMethod('clearAllPressedEvents');
  }

  @override
  Future<bool> setPrimaryDisplay(int displayIndex) async {
    return await methodChannel.invokeMethod('setPrimaryDisplay', {
      'displayIndex': displayIndex,
    });
  }

  @override
  Future<void> updateStaticMonitors() async {
    if (!Platform.isWindows) {
      return;
    }
    await methodChannel.invokeMethod('updateStaticMonitors');
  }
}
