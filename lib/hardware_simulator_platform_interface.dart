import 'dart:async';

import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'hardware_simulator_method_channel.dart';
import 'display_data.dart';

typedef IPhoneMouseEvent = ({bool available, bool assistive, Offset? position});
typedef CursorMovedCallback = void Function(double x, double y);
typedef CursorPressedCallback = void Function(int button, bool isDown);
typedef KeyboardPressedCallback = void Function(int button, bool isDown);
typedef KeyBlockedCallback = void Function(int keyCode, bool isDown);
typedef CursorWheelCallback = void Function(double deltaX, double deltaY);
typedef TrackpadScrollCallback = void Function(TrackpadScrollEvent event);
typedef MacOSGlobeKeyProbeCallback = void Function();
typedef MacOSGlobeKeyProbeStatusCallback = void Function(bool armed);
typedef TextInputDecisionCallback = void Function(
  TextInputDecision decision,
);
@Deprecated('Use TextInputDecisionCallback instead.')
typedef WindowsTextInputDecisionCallback = TextInputDecisionCallback;
typedef CursorImageUpdatedCallback = void Function(
    int message, int messageInfo, Uint8List cursorImage);
typedef CursorPositionUpdatedCallback = void Function(
    int message, int screenId, double xPercent, double yPercent);
typedef DisplayCountChangedCallback = void Function(int displayCount);

/// Platform-independent lifecycle for a native precision trackpad gesture.
enum TrackpadScrollPhase {
  none,
  mayBegin,
  began,
  changed,
  stationary,
  ended,
  cancelled,
}

/// A precision trackpad scroll event captured by the platform embedder.
///
/// [x] and [y] use Flutter view coordinates. Deltas use page direction:
/// positive x scrolls right and positive y scrolls down. Every platform
/// implementation normalizes its native convention to this contract. The
/// resulting page direction follows the user's platform scroll-direction
/// preference.
@immutable
class TrackpadScrollEvent {
  const TrackpadScrollEvent({
    required this.x,
    required this.y,
    required this.deltaX,
    required this.deltaY,
    required this.phase,
    required this.isMomentum,
  });

  final double x;
  final double y;
  final double deltaX;
  final double deltaY;
  final TrackpadScrollPhase phase;
  final bool isMomentum;
}

/// 远端主鼠标、触摸或笔抬起后，Host 原生可访问性 API 给出的软件盘决策。
///
/// [active] 为 true 时应弹出软件盘，否则应收起。[secure] 只在 UIA 明确判断
/// 当前可编辑控件是否为密码框时取 true 或 false；无法确认或 [active] 为 false
/// 时为 null。[editFocusRequestId] 原样返回触发检查的 Dart 请求标识。
@immutable
class TextInputDecision {
  const TextInputDecision({
    required this.active,
    required this.secure,
    this.editFocusRequestId,
  });

  factory TextInputDecision.fromMap(Map<Object?, Object?> map) {
    final active = map['active'] == true;
    final secure = map['secure'];
    return TextInputDecision(
      active: active,
      secure: active && secure is bool ? secure : null,
      editFocusRequestId: map['editFocusRequestId'] is int
          ? map['editFocusRequestId'] as int
          : null,
    );
  }

  final bool active;
  final bool? secure;
  final int? editFocusRequestId;
}

@Deprecated('Use TextInputDecision instead.')
typedef WindowsTextInputDecision = TextInputDecision;

abstract class HardwareSimulatorPlatform extends PlatformInterface {
  Future<void> acknowledgeMacOSSystemShortcutCapture(
      String owner, int challenge) async {}
  Stream<Map<String, dynamic>> get macOSSystemShortcutEvents =>
      const Stream.empty();
  Future<bool> setMacOSSystemShortcutCapture(
          String owner, bool enabled) async =>
      false;

  /// Constructs a HardwareSimulatorPlatform.
  HardwareSimulatorPlatform() : super(token: _token);

  static final Object _token = Object();

  static HardwareSimulatorPlatform _instance = MethodChannelHardwareSimulator();

  /// The default instance of [HardwareSimulatorPlatform] to use.
  ///
  /// Defaults to [MethodChannelHardwareSimulator].
  static HardwareSimulatorPlatform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [HardwareSimulatorPlatform] when
  /// they register themselves.
  static set instance(HardwareSimulatorPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> getPlatformVersion() {
    throw UnimplementedError('platformVersion() has not been implemented.');
  }

  /// macOS only. Returns the current process's live TCC permission status as a
  /// map with keys `screenCapture`, `inputInjection`, `accessibility`. Does not
  /// prompt. On non-macOS platforms returns an empty map.
  Future<Map<String, bool>> checkMacOSPermissions() async {
    return const <String, bool>{};
  }

  /// macOS only. Asks macOS to show the consent prompt for [type]
  /// (`screenCapture`, `inputInjection`, or `accessibility`), opening System
  /// Settings if no auto-prompt is available. Returns the granted state after
  /// the request.
  Future<bool> requestMacOSPermission(String type) async {
    return false;
  }

  /// macOS only. Opens the given Privacy & Security pane in System Settings.
  /// [section] is one of `screenCapture`, `accessibility`, `inputMonitoring`.
  Future<void> openMacOSPrivacySettings(String section) async {}

  Future<bool?> getIsMouseConnected() {
    throw UnimplementedError('getIsMouseConnected() has not been implemented.');
  }

  Future<int?> getMonitorCount() async {
    // if not implemented, just care about main monitor.
    return 1;
  }

  Future<bool> registerService() async {
    return false;
  }

  Future<void> setDesktopServiceAvailable(bool available) async {
    return;
  }

  Future<void> unregisterService() async {
    return;
  }

  Future<bool> isRunningAsSystem() async {
    return true;
  }

  Future<void> showNotification(String content) async {
    return;
  }

  /// Native confirmation/revocation where capture is asynchronous.
  Stream<bool> get pointerCaptureChanges => const Stream.empty();

  /// 仅 iPhone 发送鼠标连接状态和系统指针在 Flutter 视图中的坐标。
  Stream<IPhoneMouseEvent> get iPhoneMouseChanges => const Stream.empty();

  Future<void> lockCursorWithRelativeSender(int handle) async {
    throw UnsupportedError('Native relative cursor sender is not supported');
  }

  Future<void> lockCursor() async {
    // if not implemented, just care about main monitor.
    print("lockCursor called but not supported.");
  }

  Future<void> unlockCursor() async {
    // if not implemented, just care about main monitor.
    print("unlockCursor called but not supported.");
  }

  Future<void> unlockCursorAndReseed(
    double windowXPercent,
    double windowYPercent,
  ) async {
    await unlockCursor();
  }

  void addCursorMoved(CursorMovedCallback callback) async {
    print("addCursorMoved called but not supported.");
  }

  void removeCursorMoved(CursorMovedCallback callback) {
    throw UnimplementedError('removeCursorMoved() has not been implemented.');
  }

  void addCursorPressed(CursorPressedCallback callback) {
    throw UnimplementedError('addCursorPressed() has not been implemented.');
  }

  void removeCursorPressed(CursorPressedCallback callback) {
    throw UnimplementedError('removeCursorPressed() has not been implemented.');
  }

  void addKeyboardPressed(KeyboardPressedCallback callback) {
    throw UnimplementedError('addKeyboardPressed() has not been implemented.');
  }

  void removeKeyboardPressed(KeyboardPressedCallback callback) {
    throw UnimplementedError('removeCursorPressed() has not been implemented.');
  }

  Future<bool> putImmersiveModeEnabled(bool enabled) {
    throw UnimplementedError(
        'putImmersiveModeEnabled() has not been implemented.');
  }

  /// When Immersive Mode is enabled, the callback will be called when a key is blocked(e.g. Alt+Tab, the Tab key is blocked).
  void addKeyBlocked(KeyBlockedCallback callback) {
    throw UnimplementedError('addKeyBlocked() has not been implemented.');
  }

  void removeKeyBlocked(KeyBlockedCallback callback) {
    throw UnimplementedError('removeKeyBlocked() has not been implemented.');
  }

  void addCursorWheel(CursorWheelCallback callback) {
    throw UnimplementedError('addCursorWheel() has not been implemented.');
  }

  void removeCursorWheel(CursorWheelCallback callback) {
    throw UnimplementedError('removeCursorWheel() has not been implemented.');
  }

  /// Registers for native precision trackpad scrolling when implemented.
  void addTrackpadScroll(TrackpadScrollCallback callback) {}

  /// Removes a previously registered precision trackpad listener.
  void removeTrackpadScroll(TrackpadScrollCallback callback) {}

  /// Starts native precision trackpad capture.
  ///
  /// Returns false on platforms that have not implemented the unified source.
  Future<bool> startTrackpadScrollCapture() async {
    return false;
  }

  /// Stops native precision trackpad capture when implemented.
  Future<void> stopTrackpadScrollCapture() async {}

  /// Registers for the macOS input-source capture when implemented.
  void addMacOSGlobeKeyProbe(MacOSGlobeKeyProbeCallback callback) {}

  /// Removes a macOS input-source capture listener.
  void removeMacOSGlobeKeyProbe(MacOSGlobeKeyProbeCallback callback) {}

  /// Registers for the native-capture availability status.
  void addMacOSGlobeKeyProbeStatus(
    MacOSGlobeKeyProbeStatusCallback callback,
  ) {}

  /// Removes a native-capture availability status listener.
  void removeMacOSGlobeKeyProbeStatus(
    MacOSGlobeKeyProbeStatusCallback callback,
  ) {}

  /// Starts the macOS input-source capture.
  Future<bool> startMacOSGlobeKeyProbe() async {
    return false;
  }

  /// Stops the macOS input-source capture.
  ///
  /// Returns true when any temporary controller key remap is restored and
  /// confirmed. False means native recovery continues in the background; the
  /// remote capture path itself has still stopped immediately.
  Future<bool> stopMacOSGlobeKeyProbe() async {
    return true;
  }

  /// Asks a macOS Host to select its next enabled, selectable input source.
  /// Other platforms return false without changing any input source.
  Future<bool> selectNextMacOSInputSource() async {
    return false;
  }

  /// 注册 Host 远端点击后的文本输入决策。
  void addTextInputDecision(
    TextInputDecisionCallback callback,
  ) {
    addWindowsTextInputDecision(callback);
  }

  /// 移除 Host 软件盘决策监听器。
  void removeTextInputDecision(
    TextInputDecisionCallback callback,
  ) {
    removeWindowsTextInputDecision(callback);
  }

  /// 启动原生编辑焦点检测；不支持的平台返回 false。
  Future<bool> startTextInputDecisionCapture() {
    return startWindowsTextInputDecisionCapture();
  }

  /// 停止原生编辑焦点检测。
  Future<void> stopTextInputDecisionCapture() {
    return stopWindowsTextInputDecisionCapture();
  }

  @Deprecated('Use addTextInputDecision instead.')
  void addWindowsTextInputDecision(
    WindowsTextInputDecisionCallback callback,
  ) {}

  @Deprecated('Use removeTextInputDecision instead.')
  void removeWindowsTextInputDecision(
    WindowsTextInputDecisionCallback callback,
  ) {}

  @Deprecated('Use startTextInputDecisionCapture instead.')
  Future<bool> startWindowsTextInputDecisionCapture() async {
    return false;
  }

  @Deprecated('Use stopTextInputDecisionCapture instead.')
  Future<void> stopWindowsTextInputDecisionCapture() async {}

  void addCursorImageUpdated(
      CursorImageUpdatedCallback callback, int callbackId, bool hookAll) {
    throw UnimplementedError(
        'addCursorImageUpdated() has not been implemented.');
  }

  void removeCursorImageUpdated(int callbackId) {
    throw UnimplementedError(
        'removeCursorImageUpdated() has not been implemented.');
  }

  void addCursorPositionUpdated(
      CursorPositionUpdatedCallback callback, int callbackId) {
    throw UnimplementedError(
        'addCursorPositionUpdated() has not been implemented.');
  }

  void removeCursorPositionUpdated(int callbackId) {
    throw UnimplementedError(
        'removeCursorPositionUpdated() has not been implemented.');
  }

  // Display count change callbacks
  void addDisplayCountChangedCallback(
      DisplayCountChangedCallback callback, int callbackId) {
    throw UnimplementedError(
        'addDisplayCountChangedCallback() has not been implemented.');
  }

  void removeDisplayCountChangedCallback(int callbackId) {
    throw UnimplementedError(
        'removeDisplayCountChangedCallback() has not been implemented.');
  }

  Future<void> performKeyEvent(int keyCode, bool isDown) async {
    throw UnimplementedError('performKeyEvent() has not been implemented.');
  }

  Future<Map<String, dynamic>> getLinuxTextInputSetup() async => {};

  Future<bool> setLinuxTextInputSetup(String expected, String value) async =>
      false;

  Future<bool> isLinuxEditFocusAvailable() async => false;

  Future<bool> isLinuxTextInputAvailable() async => false;

  Future<int> prepareLinuxTextInput() async => 0;

  Future<void> finishLinuxTextInput(
      int token, int backspaces, String text) async {
    throw UnimplementedError(
        'finishLinuxTextInput() has not been implemented.');
  }

  Future<void> performTextInput(String text) async {
    throw UnimplementedError('performTextInput() has not been implemented.');
  }

  bool windowsMappingDiagnostics = false;

  // Relative mouse movement.
  Future<void> performMouseMoveRelative(
      double deltax, double deltay, int screenId) async {
    throw UnimplementedError(
        'performMouseMoveRelative() has not been implemented.');
  }

  // Absolute mouse movement. x, y is the percentage of the screen ranged from 0 - 1.
  Future<void> performMouseMoveAbsl(
      double percentx, double percenty, int screenId) async {
    throw UnimplementedError(
        'performMouseMoveAbsl() has not been implemented.');
  }

  // Move mouse to window position. x, y is the percentage of the current window (excluding title bar) ranged from 0 - 1.
  Future<void> performMouseMoveToWindowPosition(
      double percentx, double percenty) async {
    throw UnimplementedError(
        'performMouseMoveToWindowPosition() has not been implemented.');
  }

  Future<void> performMouseClick(
    int buttonId,
    bool isDown, {
    int? editFocusRequestId,
  }) async {
    throw UnimplementedError('performMouseClick() has not been implemented.');
  }

  /// Injects logical scroll: positive x is right, positive y is down.
  Future<void> performMouseScroll(double dx, double dy) async {
    throw UnimplementedError('performMouseScroll() has not been implemented.');
  }

  /// Injects logical continuous trackpad scrolling while preserving
  /// fractional pixels.
  Future<void> performTrackpadScroll(
    double dx,
    double dy, {
    TrackpadScrollPhase phase = TrackpadScrollPhase.none,
    bool isMomentum = false,
  }) {
    return performMouseScroll(dx, dy);
  }

  // Touch event simulation

  /// 仅 macOS 27+：为会话准备绑定指定 CGDirectDisplayID 的虚拟触屏。
  Future<bool> prepareMacOSNativeTouch(String owner, int screenId) async =>
      false;

  Future<bool> sendMacOSNativeTouch(
    String owner, {
    required int screenId,
    required int touchId,
    required double x,
    required double y,
    required String phase,
  }) async =>
      false;

  Future<void> resetMacOSNativeTouch(String owner,
      {bool dispose = false}) async {}

  Future<void> performTouchEvent(
    double x,
    double y,
    int touchId,
    bool isDown,
    int screenId, {
    int? editFocusRequestId,
  }) async {
    throw UnimplementedError('performTouchEvent() has not been implemented.');
  }

  Future<void> performTouchMove(
      double x, double y, int touchId, int screenId) async {
    throw UnimplementedError('performTouchMove() has not been implemented.');
  }

  // Pen event simulation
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
    throw UnimplementedError('performPenEvent() has not been implemented.');
  }

  Future<void> performPenMove(double x, double y, bool hasButton,
      double pressure, double rotation, double tilt, int screenId) async {
    throw UnimplementedError('performPenMove() has not been implemented.');
  }

  Future<void> performPenHover(double x, double y, int screenId) async {
    throw UnimplementedError('performPenHover() has not been implemented.');
  }

  Stream<GamepadRumbleEvent> get gamepadRumbleEvents => const Stream.empty();
  Future<void> subscribeGamepadRumble(int id, int token) async {}

  Future<int> createGameController() async {
    throw UnimplementedError(
        'createGameController() has not been implemented.');
  }

  Future<void> removeGameController(int controllerId) async {
    throw UnimplementedError(
        'removeGameController() has not been implemented.');
  }

  Future<void> doControllerAction(int controllerId, String action) async {
    throw UnimplementedError(
        'removeGameController() has not been implemented.');
  }

  Future<bool> ensureConsoleForDisplay() {
    throw UnimplementedError(
        'ensureConsoleForDisplay() has not been implemented.');
  }

  Future<bool> recoverFailedParsecVdd() async => false;

  Future<bool> initParsecVdd() {
    throw UnimplementedError('initParsecVdd() has not been implemented.');
  }

  Future<int> createDisplay({
    bool exclusive = false,
    bool retainModes = false,
    List<Map<String, dynamic>>? configs,
  }) {
    throw UnimplementedError('createDisplay() has not been implemented.');
  }

  Future<bool> finishWindowsExclusive(int uid) => throw UnimplementedError();

  Future<bool> removeDisplay(int displayUid) {
    throw UnimplementedError('removeDisplay() has not been implemented.');
  }

  Future<int> getAllDisplays() {
    throw UnimplementedError('getAllDisplays() has not been implemented.');
  }

  Future<List<DisplayData>> getDisplayList() {
    throw UnimplementedError('getDisplayList() has not been implemented.');
  }

  Future<bool> changeDisplaySettings(
      int displayUid, int width, int height, int refreshRate,
      {int? bitDepth}) {
    throw UnimplementedError(
        'changeDisplaySettings() has not been implemented.');
  }

  Future<List<Map<String, dynamic>>> getDisplayConfigs(int displayUid) {
    throw UnimplementedError('getDisplayConfigs() has not been implemented.');
  }

  Future<List<Map<String, dynamic>>> getCustomDisplayConfigs() {
    throw UnimplementedError(
        'getCustomDisplayConfigs() has not been implemented.');
  }

  Future<bool> setCustomDisplayConfigs(List<Map<String, dynamic>> configs) {
    throw UnimplementedError(
        'setCustomDisplayConfigs() has not been implemented.');
  }

  Future<bool> setDisplayOrientation(int displayUid, int orientation) {
    throw UnimplementedError(
        'setDisplayOrientation() has not been implemented.');
  }

  Future<int> getDisplayOrientation(int displayUid) {
    throw UnimplementedError(
        'getDisplayOrientation() has not been implemented.');
  }

  // Multi-display mode management
  Future<bool> setMultiDisplayMode(int mode, int primaryDisplayId) {
    throw UnimplementedError('setMultiDisplayMode() has not been implemented.');
  }

  Future<int> getCurrentMultiDisplayMode() {
    throw UnimplementedError(
        'getCurrentMultiDisplayMode() has not been implemented.');
  }

  // Display control APIs for setting primary display and disabling others
  Future<bool> verifyExclusiveTarget(int uid) => throw UnimplementedError();

  Future<bool> setPrimaryDisplayOnly(int displayUid) {
    throw UnimplementedError(
        'setPrimaryDisplayOnly() has not been implemented.');
  }

  Future<bool> restoreDisplayConfiguration() {
    throw UnimplementedError(
        'restoreDisplayConfiguration() has not been implemented.');
  }

  Future<bool> retainDisplayForHandoff(Map<String, dynamic> data) async =>
      false;
  Future<Map<String, dynamic>?> recoverDisplayHandoff() async => null;

  Future<bool> hasPendingConfiguration() {
    throw UnimplementedError(
        'hasPendingConfiguration() has not been implemented.');
  }

  Future<String?> getLastDisplayError() async {
    return null;
  }

  Future<void> setDragWindowContents(bool enabled) async {
    throw UnimplementedError(
        'setDragWindowContents() has not been implemented.');
  }

  Future<void> clearAllPressedEvents() async {
    throw UnimplementedError(
        'clearAllPressedEvents() has not been implemented.');
  }

  Future<bool> setPrimaryDisplay(int displayIndex) async {
    throw UnimplementedError('setPrimaryDisplay() has not been implemented.');
  }

  Future<void> updateStaticMonitors() async {
    throw UnimplementedError(
        'updateStaticMonitors() has not been implemented.');
  }
}

class GamepadRumbleEvent {
  const GamepadRumbleEvent(
      this.controllerId, this.token, this.lowFrequency, this.highFrequency);
  final int controllerId;
  final int token;
  final int lowFrequency;
  final int highFrequency;
}
