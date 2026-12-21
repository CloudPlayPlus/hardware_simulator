part of '../hardware_simulator.dart';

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
