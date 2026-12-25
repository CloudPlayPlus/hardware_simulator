part of '../hardware_simulator.dart';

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

  /// Injects one absolute move and requests Windows mapping diagnostics.
  /// A null reply means timing is unavailable. Do not replay this move.
  Future<Map<String, Object>?> traceMouseMoveAbsl(
          double percentx, double percenty, int screenId) =>
      HardwareSimulatorPlatform.instance
          .traceMouseMoveAbsl(percentx, percenty, screenId);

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
