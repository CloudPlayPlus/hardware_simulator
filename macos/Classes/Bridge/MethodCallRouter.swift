import Cocoa
import FlutterMacOS

// All channel calls and replies enter on the platform thread. The handlers
// only retain a token while background work runs. Dropping this router frees
// pending Flutter callbacks even when a device or helper is still busy.
final class MethodCallRouter {
  let displays = VirtualDisplayManager()
  let cursor: CursorMonitor
  let mouse: MouseInjector
  let scroll: ScrollInjector
  let keyboard: KeyboardInjector
  let capture = ViewerInputCapture()
  let text = MacTextInput()
  let gamepads = GamepadHandler()
  private let touch = NativeTouchHandler()
  private let system = MacSystemHandler()
  private var nextID: UInt64 = 0
  private var pending: [UInt64: FlutterResult] = [:]

  init(session: MacInputSession) {
    mouse = MouseInjector(session: session)
    cursor = CursorMonitor(session: session, displays: displays, mouse: mouse)
    scroll = ScrollInjector(session: session)
    keyboard = KeyboardInjector(session: session, layout: capture.layoutSnapshot)
    mouse.displayBounds = { [weak self] in self?.displays.displayBounds(nativeDisplayId: $0) }
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    mouse.didMove = { [weak self] in self?.cursor.updateCursorVisibilityAfterInjectedMouseMove() }
    mouse.didReleaseLeft = { [weak self] in
      self?.text.inspectMacTextInputAfterRemotePointerUp(editFocusRequestId: $0, location: $1)
    }
#endif
  }

  deinit {
    pending.removeAll()
    gamepads.methodChannel = nil
    cursor.methodChannel = nil
    capture.methodChannel = nil
    text.shutdown()
    keyboard.shutdown()
    mouse.shutdown()
  }

  func register(with registrar: FlutterPluginRegistrar, channel: FlutterMethodChannel) {
    cursor.methodChannel = channel
    cursor.defaultCursorHasher = CursorHasher()
    capture.methodChannel = channel
    text.methodChannel = channel
    gamepads.methodChannel = channel
    displays.startDisplayBoundsCache()
    capture.register(with: registrar)
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    displays.registerMacTerminationObserver()
#endif
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    // Only async handlers need a pending reply. Keep hot pointer/keyboard
    // paths allocation-free here.
    switch call.method {
    case "createGameController", "doControlAction", "removeGameController", "subscribeGamepadRumble":
      gamepads.handle(call, result: deferred(result))
    case "prepareMacOSNativeTouch", "sendMacOSNativeTouch", "resetMacOSNativeTouch":
      touch.handle(call, result: deferred(result))
    case "startTextInputDecisionCapture", "stopTextInputDecisionCapture", "performTextInput":
      text.handle(call, result: result)
    case "startTrackpadScrollCapture", "stopTrackpadScrollCapture", "acknowledgeMacOSSystemShortcutCapture",
         "setMacOSSystemShortcutCapture", "startMacOSGlobeKeyProbe", "stopMacOSGlobeKeyProbe",
         "selectNextMacOSInputSource":
      capture.handle(call, result: result)
    case "getPlatformVersion", "checkMacOSPermissions", "requestMacOSPermission",
         "openMacOSPrivacySettings", "beginActivity", "endActivity",
         "getMonitorCount":
      system.handle(call, result: result)
    case "initParsecVdd", "createDisplay", "removeDisplay",
         "getAllDisplays", "getDisplayList", "changeDisplaySettings",
         "getDisplayConfigs", "getCustomDisplayConfigs", "setCustomDisplayConfigs",
         "setDisplayOrientation", "getDisplayOrientation", "setPrimaryDisplay",
         "setMultiDisplayMode", "getCurrentMultiDisplayMode", "setPrimaryDisplayOnly",
         "restoreDisplayConfiguration", "hasPendingConfiguration", "getLastDisplayError",
         "updateStaticMonitors":
      displays.handle(call, result: deferred(result))
    case "mouseMoveA", "mouseMoveR", "mousePress", "mouseMoveToWindowPosition":
      mouse.handle(call, result: result)
    case "mouseScroll", "trackpadScroll":
      scroll.handle(call, result: result)
    case "KeyPress":
      keyboard.handle(call, result: result)
    case "clearAllPressedEvents":
      keyboard.handle(call, result: deferred(result))
    case "lockCursor", "unlockCursor", "unlockCursorAndReseed",
         "hookCursorImage", "unhookCursorImage", "hookCursorPosition",
         "unhookCursorPosition":
      cursor.handle(call, result: result)
    default:
      print("Hardware Simulator: Method called but not implemented: \(call.method)")
      if let arguments = call.arguments {
          print("Arguments: \(arguments)")
      } else {
          print("No arguments provided.")
      }
      result(nil)
    }
  }

  private func deferred(_ result: @escaping FlutterResult) -> FlutterResult {
    nextID &+= 1
    let id = nextID
    pending[id] = result
    return { [weak self] value in
      self?.pending.removeValue(forKey: id)?(value)
    }
  }
}
