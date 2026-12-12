import 'dart:async';
import 'hardware_simulator_platform_interface.dart';
export 'hardware_simulator_platform_interface.dart'
    show
        GamepadRumbleEvent,
        IPhoneMouseEvent,
        DisplayCountChangedCallback,
        MacOSGlobeKeyProbeCallback,
        MacOSGlobeKeyProbeStatusCallback,
        TrackpadScrollCallback,
        TrackpadScrollEvent,
        TrackpadScrollPhase,
        TextInputDecision,
        TextInputDecisionCallback,
        WindowsTextInputDecision,
        WindowsTextInputDecisionCallback;
import 'display_data.dart';

const bool _macOSDmgDistribution = bool.fromEnvironment(
  'CLOUDPLAYPLUS_DMG_DISTRIBUTION',
);

/// Snapshot of the macOS TCC permissions relevant to remote-control hosting.
class MacOSPermissionStatus {
  /// Screen Recording — required to capture/stream the screen.
  final bool screenCapture;

  /// Post Event / Accessibility — required to inject synthetic mouse clicks
  /// and key events. (Mouse *movement* via CGWarpMouseCursorPosition needs no
  /// permission, so it is intentionally not tracked here.)
  final bool inputInjection;

  /// Accessibility (AXIsProcessTrusted), required for editable-focus events.
  final bool accessibility;

  const MacOSPermissionStatus({
    required this.screenCapture,
    required this.inputInjection,
    required this.accessibility,
  });

  /// True when every permission needed to host a session is granted.
  bool get allGranted =>
      screenCapture &&
      inputInjection &&
      (!_macOSDmgDistribution || accessibility);

  factory MacOSPermissionStatus.fromMap(Map<String, bool> m) =>
      MacOSPermissionStatus(
        screenCapture: m['screenCapture'] ?? false,
        inputInjection: m['inputInjection'] ?? false,
        accessibility: m['accessibility'] ?? false,
      );
}

class HWKeyboard {
  HWKeyboard();
  void performKeyEvent(int keyCode, bool isDown) {
    HardwareSimulatorPlatform.instance.performKeyEvent(keyCode, isDown);
  }

  Future<Map<String, dynamic>> getLinuxTextInputSetup() =>
      HardwareSimulatorPlatform.instance.getLinuxTextInputSetup();

  Future<bool> setLinuxTextInputSetup(String expected, String value) =>
      HardwareSimulatorPlatform.instance
          .setLinuxTextInputSetup(expected, value);

  Future<bool> isLinuxEditFocusAvailable() =>
      HardwareSimulatorPlatform.instance.isLinuxEditFocusAvailable();

  Future<bool> isLinuxTextInputAvailable() =>
      HardwareSimulatorPlatform.instance.isLinuxTextInputAvailable();

  Future<int> prepareLinuxTextInput() =>
      HardwareSimulatorPlatform.instance.prepareLinuxTextInput();

  Future<void> finishLinuxTextInput(int token, int backspaces, String text) =>
      HardwareSimulatorPlatform.instance
          .finishLinuxTextInput(token, backspaces, text);

  /// Injects committed text without exposing its contents to Dart-side logs.
  Future<void> performTextInput(String text) {
    return HardwareSimulatorPlatform.instance.performTextInput(text);
  }
}

class HWMouse {
  HWMouse();

  /// Opt in to sampled geometry logs on Windows for this app instance.
  set windowsMappingDiagnostics(bool enabled) =>
      HardwareSimulatorPlatform.instance.windowsMappingDiagnostics = enabled;

  void performMouseMoveRelative(double deltax, double deltay, int screenId) {
    HardwareSimulatorPlatform.instance
        .performMouseMoveRelative(deltax, deltay, screenId);
  }

  void performMouseMoveAbsl(double percentx, double percenty, int screenId) {
    HardwareSimulatorPlatform.instance
        .performMouseMoveAbsl(percentx, percenty, screenId);
  }

  void performMouseMoveToWindowPosition(double percentx, double percenty) {
    HardwareSimulatorPlatform.instance
        .performMouseMoveToWindowPosition(percentx, percenty);
  }

  // mouse left button id 1, right button id 3
  void performMouseClick(
    int buttonId,
    bool isDown, {
    int? editFocusRequestId,
  }) {
    HardwareSimulatorPlatform.instance.performMouseClick(
      buttonId,
      isDown,
      editFocusRequestId: editFocusRequestId,
    );
  }

  /// Injects a canonical logical scroll delta.
  ///
  /// Positive x scrolls right and positive y scrolls down. Platform
  /// implementations convert these values to their native wheel conventions.
  void performMouseScroll(double dx, double dy) {
    HardwareSimulatorPlatform.instance.performMouseScroll(dx, dy);
  }

  /// Injects a continuous precision-trackpad delta without discarding
  /// fractional pixels.
  ///
  /// Positive x scrolls right and positive y scrolls down. Platforms without
  /// a native precise path may fall back to ordinary scroll injection.
  void performTrackpadScroll(
    double dx,
    double dy, {
    TrackpadScrollPhase phase = TrackpadScrollPhase.none,
    bool isMomentum = false,
  }) {
    HardwareSimulatorPlatform.instance.performTrackpadScroll(
      dx,
      dy,
      phase: phase,
      isMomentum: isMomentum,
    );
  }
}

class GameController {
  int controllerId;

  GameController(this.controllerId);
  static int _nextRumbleToken = 0;
  final int _rumbleToken = ++_nextRumbleToken;
  bool _disposed = false;
  Future<void>? _disposal;
  Stream<GamepadRumbleEvent> get rumbleEvents =>
      HardwareSimulatorPlatform.instance.gamepadRumbleEvents.where((event) =>
          !_disposed &&
          event.controllerId == controllerId &&
          event.token == _rumbleToken);
  Future<void> enableRumbleFeedback() async {
    if (_disposed) throw StateError('Game controller has been disposed');
    await HardwareSimulatorPlatform.instance
        .subscribeGamepadRumble(controllerId, _rumbleToken);
  }

  static Future<GameController?> createGameController() async {
    int id = await HardwareSimulatorPlatform.instance.createGameController();
    // creation failed.
    if (id < 0) return null;
    return GameController(id);
  }

  Future<void> dispose() {
    if (_disposal != null) return _disposal!;
    if (_disposed || controllerId < 0) return Future<void>.value();
    _disposed = true;
    return _disposal = _removeController();
  }

  Future<void> _removeController() async {
    try {
      await HardwareSimulatorPlatform.instance
          .removeGameController(controllerId);
    } catch (_) {
      _disposed = false;
      _disposal = null;
      rethrow;
    }
  }

  Future<void> simulate(String action) async {
    if (_disposed) throw StateError('Game controller has been disposed');
    await HardwareSimulatorPlatform.instance
        .doControllerAction(controllerId, action);
  }
}

class HardwareSimulator {
  //For keyboard and mouse, it is a singleton. For other hardwares like game controllers,
  //it should be plugged in and then used.
  static HWKeyboard keyboard = HWKeyboard();
  static HWMouse mouse = HWMouse();

  static bool cursorlocked = false;

  Future<String?> getPlatformVersion() {
    return HardwareSimulatorPlatform.instance.getPlatformVersion();
  }

  /// macOS only. Reads the current process's live TCC permission status.
  /// Does not prompt — safe to poll for UI display.
  static Future<MacOSPermissionStatus> checkMacOSPermissions() async {
    final m = await HardwareSimulatorPlatform.instance.checkMacOSPermissions();
    return MacOSPermissionStatus.fromMap(m);
  }

  /// macOS only. Triggers the consent prompt (or opens System Settings) for
  /// [type]: `screenCapture`, `inputInjection`, or `accessibility`. Returns the
  /// granted state after the request.
  static Future<bool> requestMacOSPermission(String type) {
    return HardwareSimulatorPlatform.instance.requestMacOSPermission(type);
  }

  /// macOS only. Opens a Privacy & Security pane in System Settings.
  /// [section]: `screenCapture`, `accessibility`, or `inputMonitoring`.
  static Future<void> openMacOSPrivacySettings(String section) {
    return HardwareSimulatorPlatform.instance.openMacOSPrivacySettings(section);
  }

  //Only used for ios and android.
  static Future<bool?> getIsMouseConnected() {
    return HardwareSimulatorPlatform.instance.getIsMouseConnected();
  }

  static Future<int?> getMonitorCount() async {
    return HardwareSimulatorPlatform.instance.getMonitorCount();
  }

  static Future<bool> registerService() {
    return HardwareSimulatorPlatform.instance.registerService();
  }

  static Future<void> setDesktopServiceAvailable(bool available) {
    return HardwareSimulatorPlatform.instance
        .setDesktopServiceAvailable(available);
  }

  static Future<void> unregisterService() {
    return HardwareSimulatorPlatform.instance.unregisterService();
  }

  static Future<bool?> isRunningAsSystem() {
    return HardwareSimulatorPlatform.instance.isRunningAsSystem();
  }

  static Future<bool> putImmersiveModeEnabled(bool enabled) {
    return HardwareSimulatorPlatform.instance.putImmersiveModeEnabled(enabled);
  }

  static Future<void> showNotification(String content) {
    return HardwareSimulatorPlatform.instance.showNotification(content);
  }

  /// Native confirmation/revocation where capture is asynchronous.
  static Stream<bool> get pointerCaptureChanges =>
      HardwareSimulatorPlatform.instance.pointerCaptureChanges;

  static Stream<IPhoneMouseEvent> get iPhoneMouseChanges =>
      HardwareSimulatorPlatform.instance.iPhoneMouseChanges;

  static Future<void> lockCursor({int nativeRelativeSender = 0}) async {
    cursorlocked = true;
    return nativeRelativeSender == 0
        ? HardwareSimulatorPlatform.instance.lockCursor()
        : HardwareSimulatorPlatform.instance
            .lockCursorWithRelativeSender(nativeRelativeSender);
  }

  static Future<void> unlockCursor() async {
    if (!cursorlocked) return;
    cursorlocked = false;
    return HardwareSimulatorPlatform.instance.unlockCursor();
  }

  /// Unlocks the local cursor and re-seeds it inside the Flutter window.
  ///
  /// Desktop implementations must not report the programmatic cursor movement
  /// back through the normal pointer-movement input path.
  static Future<void> unlockCursorAndReseed(
    double windowXPercent,
    double windowYPercent,
  ) async {
    if (!cursorlocked) return;
    cursorlocked = false;
    return HardwareSimulatorPlatform.instance.unlockCursorAndReseed(
      windowXPercent,
      windowYPercent,
    );
  }

  static void addCursorMoved(CursorMovedCallback callback) {
    HardwareSimulatorPlatform.instance.addCursorMoved(callback);
  }

  static void removeCursorMoved(CursorMovedCallback callback) {
    HardwareSimulatorPlatform.instance.removeCursorMoved(callback);
  }

  static void addCursorPressed(CursorPressedCallback callback) {
    HardwareSimulatorPlatform.instance.addCursorPressed(callback);
  }

  static void removeCursorPressed(CursorPressedCallback callback) {
    HardwareSimulatorPlatform.instance.removeCursorPressed(callback);
  }

  static void addKeyboardPressed(CursorPressedCallback callback) {
    HardwareSimulatorPlatform.instance.addKeyboardPressed(callback);
  }

  static void removeKeyboardPressed(CursorPressedCallback callback) {
    HardwareSimulatorPlatform.instance.removeKeyboardPressed(callback);
  }

  static void addKeyBlocked(KeyBlockedCallback callback) {
    HardwareSimulatorPlatform.instance.addKeyBlocked(callback);
  }

  static Stream<Map<String, dynamic>> get macOSSystemShortcutEvents =>
      HardwareSimulatorPlatform.instance.macOSSystemShortcutEvents;
  static Future<void> acknowledgeMacOSSystemShortcutCapture(
          String owner, int challenge) =>
      HardwareSimulatorPlatform.instance
          .acknowledgeMacOSSystemShortcutCapture(owner, challenge);
  static Future<bool> setMacOSSystemShortcutCapture(
    String owner,
    bool enabled,
  ) =>
      HardwareSimulatorPlatform.instance.setMacOSSystemShortcutCapture(
        owner,
        enabled,
      );

  static void removeKeyBlocked(KeyBlockedCallback callback) {
    HardwareSimulatorPlatform.instance.removeKeyBlocked(callback);
  }

  static void addCursorWheel(CursorWheelCallback callback) {
    HardwareSimulatorPlatform.instance.addCursorWheel(callback);
  }

  static void removeCursorWheel(CursorWheelCallback callback) {
    HardwareSimulatorPlatform.instance.removeCursorWheel(callback);
  }

  /// Registers for precision trackpad scrolling captured by the native
  /// platform embedder.
  static void addTrackpadScroll(TrackpadScrollCallback callback) {
    HardwareSimulatorPlatform.instance.addTrackpadScroll(callback);
  }

  static void removeTrackpadScroll(TrackpadScrollCallback callback) {
    HardwareSimulatorPlatform.instance.removeTrackpadScroll(callback);
  }

  /// Registers for the focus-scoped macOS input-source capture.
  static void addMacOSGlobeKeyProbe(MacOSGlobeKeyProbeCallback callback) {
    HardwareSimulatorPlatform.instance.addMacOSGlobeKeyProbe(callback);
  }

  static void removeMacOSGlobeKeyProbe(MacOSGlobeKeyProbeCallback callback) {
    HardwareSimulatorPlatform.instance.removeMacOSGlobeKeyProbe(callback);
  }

  static void addMacOSGlobeKeyProbeStatus(
    MacOSGlobeKeyProbeStatusCallback callback,
  ) {
    HardwareSimulatorPlatform.instance.addMacOSGlobeKeyProbeStatus(callback);
  }

  static void removeMacOSGlobeKeyProbeStatus(
    MacOSGlobeKeyProbeStatusCallback callback,
  ) {
    HardwareSimulatorPlatform.instance.removeMacOSGlobeKeyProbeStatus(
      callback,
    );
  }

  /// Starts the focus-scoped macOS input-source key capture.
  static Future<bool> startMacOSGlobeKeyProbe() {
    return HardwareSimulatorPlatform.instance.startMacOSGlobeKeyProbe();
  }

  /// Stops the focus-scoped macOS input-source key capture and restores any
  /// temporary key mapping when possible.
  static Future<bool> stopMacOSGlobeKeyProbe() {
    return HardwareSimulatorPlatform.instance.stopMacOSGlobeKeyProbe();
  }

  /// macOS Host only. Cycles the Host's own enabled input-source list.
  static Future<bool> selectNextMacOSInputSource() {
    return HardwareSimulatorPlatform.instance.selectNextMacOSInputSource();
  }

  /// 注册 Host 远端点击后的软件盘决策。
  static void addTextInputDecision(
    TextInputDecisionCallback callback,
  ) {
    HardwareSimulatorPlatform.instance.addTextInputDecision(callback);
  }

  static void removeTextInputDecision(
    TextInputDecisionCallback callback,
  ) {
    HardwareSimulatorPlatform.instance.removeTextInputDecision(callback);
  }

  @Deprecated('Use addTextInputDecision instead.')
  static void addWindowsTextInputDecision(
    WindowsTextInputDecisionCallback callback,
  ) {
    addTextInputDecision(callback);
  }

  @Deprecated('Use removeTextInputDecision instead.')
  static void removeWindowsTextInputDecision(
    WindowsTextInputDecisionCallback callback,
  ) {
    removeTextInputDecision(callback);
  }

  // ignore: constant_identifier_names
  static const int CURSOR_INVISIBLE = 1;
  // ignore: constant_identifier_names
  static const int CURSOR_VISIBLE = 2;
  // ignore: constant_identifier_names
  static const int CURSOR_UPDATED_DEFAULT = 3;
  // ignore: constant_identifier_names
  static const int CURSOR_UPDATED_IMAGE = 4;
  // ignore: constant_identifier_names
  static const int CURSOR_UPDATED_CACHED = 5;
  // ignore: constant_identifier_names
  static const int CURSOR_POSITION_CHANGED = 6;

  static const int CURSOR_TOUCH_SUPPRESSED = 8;

  // hook_all means we stream cursor image including standard system cursor.
  static void addCursorImageUpdated(
      CursorImageUpdatedCallback callback, int callbackId, bool hookAll) {
    HardwareSimulatorPlatform.instance
        .addCursorImageUpdated(callback, callbackId, hookAll);
  }

  static void removeCursorImageUpdated(int callbackId) {
    HardwareSimulatorPlatform.instance.removeCursorImageUpdated(callbackId);
  }

  // Monitor cursor position changes with screenId, xPercent, yPercent
  static void addCursorPositionUpdated(
      CursorPositionUpdatedCallback callback, int callbackId) {
    HardwareSimulatorPlatform.instance
        .addCursorPositionUpdated(callback, callbackId);
  }

  static void removeCursorPositionUpdated(int callbackId) {
    HardwareSimulatorPlatform.instance.removeCursorPositionUpdated(callbackId);
  }

  // Display count change callbacks
  static void addDisplayCountChangedCallback(
      DisplayCountChangedCallback callback, int callbackId) {
    HardwareSimulatorPlatform.instance
        .addDisplayCountChangedCallback(callback, callbackId);
  }

  static void removeDisplayCountChangedCallback(int callbackId) {
    HardwareSimulatorPlatform.instance
        .removeDisplayCountChangedCallback(callbackId);
  }

  HWKeyboard getKeyboard() {
    return HWKeyboard();
  }

  HWMouse getMouse() {
    return HWMouse();
  }

  /// 仅 macOS 27+：为会话准备绑定指定 CGDirectDisplayID 的虚拟触屏。
  static Future<bool> prepareMacOSNativeTouch(String owner, int screenId) =>
      HardwareSimulatorPlatform.instance
          .prepareMacOSNativeTouch(owner, screenId);

  static Future<bool> sendMacOSNativeTouch(
    String owner, {
    required int screenId,
    required int touchId,
    required double x,
    required double y,
    required String phase,
  }) =>
      HardwareSimulatorPlatform.instance.sendMacOSNativeTouch(owner,
          screenId: screenId, touchId: touchId, x: x, y: y, phase: phase);

  static Future<void> resetMacOSNativeTouch(String owner,
          {bool dispose = false}) =>
      HardwareSimulatorPlatform.instance
          .resetMacOSNativeTouch(owner, dispose: dispose);

  static void performTouchEvent(
    double x,
    double y,
    int touchId,
    bool isDown,
    int screenId, {
    int? editFocusRequestId,
  }) {
    HardwareSimulatorPlatform.instance.performTouchEvent(
      x,
      y,
      touchId,
      isDown,
      screenId,
      editFocusRequestId: editFocusRequestId,
    );
  }

  static void performTouchMove(double x, double y, int touchId, int screenId) {
    HardwareSimulatorPlatform.instance
        .performTouchMove(x, y, touchId, screenId);
  }

  static void performPenEvent(
    double x,
    double y,
    bool isDown,
    bool hasButton,
    double pressure,
    double rotation,
    double tilt,
    int screenId, {
    int? editFocusRequestId,
  }) {
    HardwareSimulatorPlatform.instance.performPenEvent(
      x,
      y,
      isDown,
      hasButton,
      pressure,
      rotation,
      tilt,
      screenId,
      editFocusRequestId: editFocusRequestId,
    );
  }

  static void performPenMove(double x, double y, bool hasButton,
      double pressure, double rotation, double tilt, int screenId) {
    HardwareSimulatorPlatform.instance
        .performPenMove(x, y, hasButton, pressure, rotation, tilt, screenId);
  }

  static void performPenHover(double x, double y, int screenId) {
    HardwareSimulatorPlatform.instance.performPenHover(x, y, screenId);
  }

  static Future<GameController?> createGameController() {
    return GameController.createGameController();
  }

  static Future<void> clearAllPressedEvents() async {
    await HardwareSimulatorPlatform.instance.clearAllPressedEvents();
  }

  static Future<bool> setPrimaryDisplay(int displayIndex) async {
    return await HardwareSimulatorPlatform.instance
        .setPrimaryDisplay(displayIndex);
  }

  static Future<bool> ensureConsoleForDisplay() {
    return HardwareSimulatorPlatform.instance.ensureConsoleForDisplay();
  }

  static Future<bool> initParsecVdd() {
    return HardwareSimulatorPlatform.instance.initParsecVdd();
  }

  static Future<bool> recoverFailedParsecVdd() =>
      HardwareSimulatorPlatform.instance.recoverFailedParsecVdd();

  static Future<int> createDisplay({
    bool exclusive = false,
    bool retainModes = false,
    List<Map<String, dynamic>>? configs,
  }) {
    return HardwareSimulatorPlatform.instance.createDisplay(
        configs: configs, exclusive: exclusive, retainModes: retainModes);
  }

  static Future<bool> finishWindowsExclusive(int uid) =>
      HardwareSimulatorPlatform.instance.finishWindowsExclusive(uid);

  static Future<bool> removeDisplay(int displayUid) {
    return HardwareSimulatorPlatform.instance.removeDisplay(displayUid);
  }

  static Future<int> getAllDisplays() {
    return HardwareSimulatorPlatform.instance.getAllDisplays();
  }

  static Future<List<DisplayData>> getDisplayList() {
    return HardwareSimulatorPlatform.instance.getDisplayList();
  }

  static Future<bool> changeDisplaySettings(
      int displayUid, int width, int height, int refreshRate,
      {int? bitDepth}) {
    return HardwareSimulatorPlatform.instance.changeDisplaySettings(
        displayUid, width, height, refreshRate,
        bitDepth: bitDepth);
  }

  static Future<List<Map<String, dynamic>>> getDisplayConfigs(int displayUid) {
    return HardwareSimulatorPlatform.instance.getDisplayConfigs(displayUid);
  }

  static Future<List<Map<String, dynamic>>> getCustomDisplayConfigs() {
    return HardwareSimulatorPlatform.instance.getCustomDisplayConfigs();
  }

  static Future<bool> setCustomDisplayConfigs(
      List<Map<String, dynamic>> configs) {
    return HardwareSimulatorPlatform.instance.setCustomDisplayConfigs(configs);
  }

  // Display orientation management
  static Future<bool> setDisplayOrientation(
      int displayUid, DisplayOrientation orientation) {
    return HardwareSimulatorPlatform.instance
        .setDisplayOrientation(displayUid, orientation.index);
  }

  static Future<DisplayOrientation> getDisplayOrientation(
      int displayUid) async {
    int orientationIndex = await HardwareSimulatorPlatform.instance
        .getDisplayOrientation(displayUid);
    return DisplayOrientation.values[orientationIndex];
  }

  // Multi-display mode management
  static Future<bool> setMultiDisplayMode(MultiDisplayMode mode,
      {int primaryDisplayId = 0}) {
    return HardwareSimulatorPlatform.instance
        .setMultiDisplayMode(mode.index, primaryDisplayId);
  }

  static Future<MultiDisplayMode> getCurrentMultiDisplayMode() async {
    int modeIndex =
        await HardwareSimulatorPlatform.instance.getCurrentMultiDisplayMode();
    if (modeIndex >= 0 && modeIndex < MultiDisplayMode.values.length) {
      return MultiDisplayMode.values[modeIndex];
    }
    return MultiDisplayMode.unknown;
  }

  // Display control APIs for setting primary display and disabling others
  static Future<bool> verifyExclusiveTarget(int uid) =>
      HardwareSimulatorPlatform.instance.verifyExclusiveTarget(uid);

  static Future<bool> setPrimaryDisplayOnly(int displayUid) {
    return HardwareSimulatorPlatform.instance.setPrimaryDisplayOnly(displayUid);
  }

  static Future<bool> restoreDisplayConfiguration() {
    return HardwareSimulatorPlatform.instance.restoreDisplayConfiguration();
  }

  static Future<bool> retainDisplayForHandoff(Map<String, dynamic> data) =>
      HardwareSimulatorPlatform.instance.retainDisplayForHandoff(data);
  static Future<Map<String, dynamic>?> recoverDisplayHandoff() =>
      HardwareSimulatorPlatform.instance.recoverDisplayHandoff();

  static Future<bool> hasPendingConfiguration() {
    return HardwareSimulatorPlatform.instance.hasPendingConfiguration();
  }

  static Future<String?> getLastDisplayError() {
    return HardwareSimulatorPlatform.instance.getLastDisplayError();
  }

  static Future<void> setDragWindowContents(bool enabled) {
    return HardwareSimulatorPlatform.instance.setDragWindowContents(enabled);
  }

  static Future<void> updateStaticMonitors() {
    return HardwareSimulatorPlatform.instance.updateStaticMonitors();
  }
}

// Enums for display management
enum DisplayOrientation {
  landscape, // Angle0
  portrait, // Angle90
  landscapeFlipped, // Angle180
  portraitFlipped // Angle270
}

enum DisplayTopologyMode {
  extend, // Extend desktop
  duplicate, // Mirror/Duplicate displays
  internal, // Internal display only
  external, // External display only
  clone // Clone mode
}
