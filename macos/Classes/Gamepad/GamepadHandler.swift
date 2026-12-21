import Cocoa
import FlutterMacOS

final class GamepadHandler {
  weak var methodChannel: FlutterMethodChannel?
  private let gamepadQueue = DispatchQueue(label: "com.cloudplayplus.gamepad")
  private var gamepads: [Int: AnyObject] = [:]
  private var nextGamepadID = 0
  private var rumbleTokens: [Int: Int] = [:]

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "createGameController", "doControlAction", "removeGameController", "subscribeGamepadRumble":
      #if canImport(CoreHID)
      if #available(macOS 10.15, *) {
        let method = call.method
        let args = call.arguments as? [String: Any]
        gamepadQueue.async { [self] in
          func finish(_ value: Any?) { DispatchQueue.main.async { result(value) } }
          if method == "createGameController" {
            let id = nextGamepadID
            guard let pad = MacOSVirtualGamepad(queue: gamepadQueue, rumble: { [weak self] low, high in
              guard let self = self, let token = self.rumbleTokens[id] else { return }
              DispatchQueue.main.async {
                self.methodChannel?.invokeMethod("onGamepadRumble", arguments: ["id": id, "token": token, "low": low, "high": high])
              }
            }) else { finish(-1); return }
            nextGamepadID += 1
            gamepads[id] = pad
            finish(id)
            return
          }
          guard let id = args?["id"] as? Int, let pad = gamepads[id] as? MacOSVirtualGamepad else {
            finish(FlutterError(code: "unknown_gamepad", message: "Unknown controller", details: nil)); return
          }
          switch method {
          case "removeGameController":
            rumbleTokens.removeValue(forKey: id)
            gamepads.removeValue(forKey: id)
            finish(1)
          case "subscribeGamepadRumble":
            rumbleTokens[id] = args?["token"] as? Int
            finish(nil)
          default:
            guard let action = args?["action"] as? String, let report = MacOSGamepadReport.encode(action), pad.send(report) else {
              finish(FlutterError(code: "gamepad_input_failed", message: "Invalid snapshot or HID report failed", details: nil)); return
            }
            finish(nil)
          }
        }
        return
      }
      #endif
      result(call.method == "createGameController" ? -1 : nil)
    default: result(FlutterMethodNotImplemented)
    }
  }
}
