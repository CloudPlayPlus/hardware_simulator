import Cocoa
import FlutterMacOS

final class NativeTouchHandler {
  private let nativeTouchQueue = DispatchQueue(label: "com.cloudplayplus.native-touch")
  private var nativeTouchDevices: [String: MacOSNativeTouch] = [:]

  private func macOSNativeTouchLog(_ message: String) {
#if CPP_LOG_AVAILABLE
    guard let emit = macOSCppLogEmit else { return }
    "RD_NATIVE_TOUCH".withCString { tag in
      message.withCString { emit(2, tag, $0) }
    }
#endif
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "prepareMacOSNativeTouch":
      guard let args = call.arguments as? [String: Any],
            let owner = args["owner"] as? String, !owner.isEmpty,
            let screen = args["screenId"] as? Int, let display = UInt32(exactly: screen) else { result(false); return }
      nativeTouchQueue.async { [self] in
        if nativeTouchDevices[owner]?.display != display {
          nativeTouchDevices.removeValue(forKey: owner)
          nativeTouchDevices[owner] = MacOSNativeTouch.create(display: display)
        }
        let ready = nativeTouchDevices[owner] != nil
        macOSNativeTouchLog("native_touch prepared=\(ready) display=\(display)")
        DispatchQueue.main.async { result(ready) }
      }
    case "sendMacOSNativeTouch":
      guard let args = call.arguments as? [String: Any],
            let owner = args["owner"] as? String,
            let screen = args["screenId"] as? Int, let display = UInt32(exactly: screen),
            let id = args["touchId"] as? Int,
            let x = args["x"] as? Double, let y = args["y"] as? Double,
            let value = args["phase"] as? String, let phase = MacOSTouchPhase(rawValue: value)
      else { result(false); return }
      nativeTouchQueue.async { [self] in
        // 切屏后的第一帧在同一队列中重建设备；旧触点由切屏清理释放。
        if let old = nativeTouchDevices[owner], old.display != display {
          nativeTouchDevices.removeValue(forKey: owner)
          nativeTouchDevices[owner] = MacOSNativeTouch.create(display: display)
        }
        let ok = nativeTouchDevices[owner]?.send(id: id, x: x, y: y, phase: phase) ?? false
        if !ok {
          nativeTouchDevices.removeValue(forKey: owner)
          macOSNativeTouchLog("native_touch report failed; device released")
        }
        DispatchQueue.main.async { result(ok) }
      }
    case "resetMacOSNativeTouch":
      guard let args = call.arguments as? [String: Any], let owner = args["owner"] as? String else { result(nil); return }
      let dispose = args["dispose"] as? Bool ?? false
      nativeTouchQueue.async { [self] in
        if dispose { nativeTouchDevices.removeValue(forKey: owner) }
        else if let device = nativeTouchDevices[owner], !device.releaseAll() {
          nativeTouchDevices.removeValue(forKey: owner)
        }
        DispatchQueue.main.async { result(nil) }
      }
    default: result(FlutterMethodNotImplemented)
    }
  }
}
