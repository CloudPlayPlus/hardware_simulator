import Cocoa
import FlutterMacOS

final class KeyboardInjector {
  private let keyboardRepeatQueue = DispatchQueue(
    label: "com.cloudplayplus.hardware-simulator.keyboard-repeat"
  )
  private var activeKeyRepeatTimer: DispatchSourceTimer?
  private var activeRepeatingWindowsKeyCode: Int?
  private var activeKeyMacCodes: [Int: CGKeyCode] = [:]
  // On the desktop, keep synthetic remote keyboard state separate from the Host's physical
  // keyboard session. This is the user-validated IME path: event flags are
  // reconstructed from remote state below, never inherited from the Host.
  private let remoteKeyboardEventSource: CGEventSource?
  private var remoteCapsLockEnabled = false

  private let layout: KeyboardLayoutSnapshot
#if DEBUG
  var keyboardPostForTesting: ((CGKeyCode, Bool, CGEventFlags, Bool) -> Void)?
  var captureRepeatForTesting: ((@escaping () -> Void) -> Void)?
  func drainForTesting() { keyboardRepeatQueue.sync {} }
#endif

  init(session: MacInputSession, layout: KeyboardLayoutSnapshot) {
    self.layout = layout
    remoteKeyboardEventSource = CGEventSource(stateID: session.keyboardState)
  }

  func shutdown() {
    keyboardRepeatQueue.sync { clearAllPressedEventsOnKeyboardQueue() }
  }

  deinit { activeKeyRepeatTimer?.cancel() }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "KeyPress":
      guard let args = call.arguments as? [String: Any],
            let code = args["code"] as? Int, let down = args["isDown"] as? Bool else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for KeyPress", details: nil))
        return
      }
      performKeyEvent(code: code, isDown: down)
      result(nil)
    case "clearAllPressedEvents":
      keyboardRepeatQueue.async { [weak self] in
        self?.clearAllPressedEventsOnKeyboardQueue()
        DispatchQueue.main.async { result(nil) }
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func postKeyboardEvent(
      macKeyCode: CGKeyCode,
      isDown: Bool,
      isRepeat: Bool
  ) {
      if macKeyCode == 0x39 {
          postCapsLockEvent(isDown: isDown)
          return
      }

      let flags = MacKeyboardEvents.keyboardFlagsForPressedKeyCodes(
        Array(activeKeyMacCodes.values),
        capsLockEnabled: remoteCapsLockEnabled &&
            layout.isKeyboardLayout
      )
#if DEBUG
      if let record = keyboardPostForTesting {
          record(macKeyCode, isDown, flags, isRepeat)
          return
      }
#endif
      _ = MacKeyboardEvents.postKey(source: remoteKeyboardEventSource, macKeyCode: macKeyCode,
                       isDown: isDown, flags: flags, isRepeat: isRepeat)
  }

  private func postCapsLockEvent(isDown: Bool) {
      if isDown {
          remoteCapsLockEnabled.toggle()
      }
      guard let flags = MacKeyboardEvents.capsLockFlagsForKeyEvent(
        currentFlags: [],
        isDown: isDown,
        capsLockEnabled: remoteCapsLockEnabled
      ) else {
          return
      }
      let capsLockEnabled = flags.contains(.maskAlphaShift)
      guard let event = CGEvent(
        keyboardEventSource: remoteKeyboardEventSource,
        virtualKey: 0x39,
        keyDown: capsLockEnabled
      ) else {
          return
      }
      event.type = .flagsChanged
      event.flags = flags
      event.post(tap: .cghidEventTap)
  }

  private func systemKeyboardRepeatDelay() -> DispatchTimeInterval {
      let ticks = systemKeyboardRepeatTicks(
        key: "InitialKeyRepeat",
        defaultTicks: 34,
        minTicks: 10,
        maxTicks: 120
      )
      return .milliseconds(ticks * 15)
  }

  private func systemKeyboardRepeatInterval() -> DispatchTimeInterval {
      let ticks = systemKeyboardRepeatTicks(
        key: "KeyRepeat",
        defaultTicks: 3,
        minTicks: 1,
        maxTicks: 20
      )
      return .milliseconds(ticks * 15)
  }

  private func systemKeyboardRepeatTicks(
      key: String,
      defaultTicks: Int,
      minTicks: Int,
      maxTicks: Int
  ) -> Int {
      guard let value = UserDefaults.standard.object(forKey: key) as? NSNumber
      else {
          return defaultTicks
      }
      return min(max(value.intValue, minTicks), maxTicks)
  }

  private func shouldAutoRepeat(windowsKeyCode: Int) -> Bool {
      switch windowsKeyCode {
      case 0x10, 0x11, 0x12, // Generic Shift / Ctrl / Alt
           0x13,             // Pause
           0x14,             // Caps Lock
           0x29, 0x2A, 0x2B, 0x2C, // Select / Print / Execute / Print Screen
           0x5B, 0x5C, 0x5D, // Command / Context Menu
           0x90, 0x91,       // Num Lock / Scroll Lock
           0xA0...0xA5,      // Left/right Shift / Ctrl / Alt
           0xA6...0xAF,      // Browser + volume keys
           0xB0...0xB3:      // Media keys
          return false
      default:
          return true
      }
  }

  private func startAutoRepeatIfNeeded(
      windowsKeyCode: Int,
      macKeyCode: CGKeyCode
  ) {
      stopActiveAutoRepeat()
      guard shouldAutoRepeat(windowsKeyCode: windowsKeyCode) else {
          return
      }
      let generation = repeatGeneration
      let tick = { [weak self] in
          guard let self, self.repeatGeneration == generation,
                self.activeKeyMacCodes[windowsKeyCode] == macKeyCode else { return }
          self.postKeyboardEvent(macKeyCode: macKeyCode, isDown: true, isRepeat: true)
      }
      activeRepeatingWindowsKeyCode = windowsKeyCode
#if DEBUG
      if let capture = captureRepeatForTesting {
          capture { [weak self] in self?.keyboardRepeatQueue.async { tick() } }
          return
      }
#endif
      let timer = DispatchSource.makeTimerSource(queue: keyboardRepeatQueue)
      timer.schedule(
        deadline: .now() + systemKeyboardRepeatDelay(),
        repeating: systemKeyboardRepeatInterval(),
        leeway: .milliseconds(3)
      )
      timer.setEventHandler(handler: tick)
      activeKeyRepeatTimer = timer
      timer.resume()
  }

  // A cancelled timer may have queued a tick before the same VK was pressed again.
  private var repeatGeneration: UInt64 = 0

  private func stopActiveAutoRepeat() {
      repeatGeneration &+= 1
      activeKeyRepeatTimer?.cancel()
      activeKeyRepeatTimer = nil
      activeRepeatingWindowsKeyCode = nil
  }

  private func stopAutoRepeatIfNeeded(windowsKeyCode: Int) {
      guard activeRepeatingWindowsKeyCode == windowsKeyCode else {
          return
      }
      stopActiveAutoRepeat()
  }

  private func handleKeyDown(windowsKeyCode: Int, macKeyCode: CGKeyCode) {
      if activeKeyMacCodes[windowsKeyCode] != nil {
          return
      }
      activeKeyMacCodes[windowsKeyCode] = macKeyCode
      postKeyboardEvent(macKeyCode: macKeyCode, isDown: true, isRepeat: false)
      startAutoRepeatIfNeeded(
        windowsKeyCode: windowsKeyCode,
        macKeyCode: macKeyCode
      )
  }

  private func handleKeyUp(windowsKeyCode: Int, macKeyCode: CGKeyCode) {
      activeKeyMacCodes.removeValue(forKey: windowsKeyCode)
      stopAutoRepeatIfNeeded(windowsKeyCode: windowsKeyCode)
      postKeyboardEvent(macKeyCode: macKeyCode, isDown: false, isRepeat: false)
  }

  private func clearAllPressedEventsOnKeyboardQueue() {
      let pressedKeyCodes = Array(activeKeyMacCodes.values)
      activeKeyMacCodes.removeAll()
      stopActiveAutoRepeat()
      for macKeyCode in pressedKeyCodes {
          postKeyboardEvent(macKeyCode: macKeyCode, isDown: false, isRepeat: false)
      }
  }

  // Dispatcher 只在提交完成后才可处理下一个输入或确认清理。
  func submitHostKey(code: Int, down: Bool) {
    guard let mac = MacKeyMap.macKeyCode(forWindowsKey: code) else { return }
    keyboardRepeatQueue.sync {
      if down {
        handleKeyDown(windowsKeyCode: code, macKeyCode: mac)
      } else {
        handleKeyUp(windowsKeyCode: code, macKeyCode: mac)
      }
    }
  }

  // Function to perform key event based on Windows key code
  private func performKeyEvent(code: Int, isDown: Bool) {
      // Reverse mapping from Windows key code to macOS key code
      guard let macKeyCode = MacKeyMap.macKeyCode(forWindowsKey: code) else {
          print("Key code \(code) not found in mapping.")
          return
      }
      keyboardRepeatQueue.async { [weak self] in
          guard let self = self else {
              return
          }
          if isDown {
              self.handleKeyDown(windowsKeyCode: code, macKeyCode: macKeyCode)
          } else {
              self.handleKeyUp(windowsKeyCode: code, macKeyCode: macKeyCode)
          }
      }
  }
}
