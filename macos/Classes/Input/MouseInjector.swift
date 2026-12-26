import Cocoa
import FlutterMacOS

final class MouseInjector {
  private var currentDisplayId: Int?
  private var lastMouseClickButtonId: Int?
  private var lastMouseClickTime: TimeInterval = 0
  private var lastMouseClickLocation: CGPoint?
  private var lastMouseClickCount: Int64 = 0
  private var activeMouseButtonId: Int?
  private var activeMouseClickCount: Int64 = 1
  private let inputSession: MacInputSession
  private let mouseEventSource: CGEventSource?
  private var injectedMouseButtonIds = Set<Int>()
  var hostDoubleClickInterval: TimeInterval?
  private let maxDoubleClickDistance: CGFloat = 6
  var displayBounds: (Int) -> CGRect? = { _ in nil }
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  var didMove: (() -> Void)?
  var didReleaseLeft: ((Int?, CGPoint?) -> Void)?
#endif
#if DEBUG
  var locationForTesting: (() -> CGPoint?)?
  var postForTesting: ((CGEventType, CGPoint, Int64) -> Void)?
#endif

  init(session: MacInputSession) {
    inputSession = session
    mouseEventSource = CGEventSource(stateID: session.mouseState)
  }

  private func mouseButton(for buttonId: Int) -> CGMouseButton? {
      switch buttonId {
      case 1:
          return .left
      case 2:
          return .center
      case 3:
          return .right
      default:
          return nil
      }
  }

  private func mouseButtonEventType(buttonId: Int, isDown: Bool) -> CGEventType? {
      switch buttonId {
      case 1:
          return isDown ? .leftMouseDown : .leftMouseUp
      case 2:
          return isDown ? .otherMouseDown : .otherMouseUp
      case 3:
          return isDown ? .rightMouseDown : .rightMouseUp
      default:
          return nil
      }
  }

  private func injectedMouseMoveEvent() -> (type: CGEventType, button: CGMouseButton) {
      if injectedMouseButtonIds.contains(1) {
          return (.leftMouseDragged, .left)
      }
      if injectedMouseButtonIds.contains(2) {
          return (.otherMouseDragged, .center)
      }
      if injectedMouseButtonIds.contains(3) {
          return (.rightMouseDragged, .right)
      }
      return (.mouseMoved, .left)
  }

  private func updateInjectedMouseButtonState(buttonId: Int, isDown: Bool) {
      if isDown {
          injectedMouseButtonIds.insert(buttonId)
      } else {
          injectedMouseButtonIds.remove(buttonId)
      }
  }

  func currentMouseLocation() -> CGPoint? {
#if DEBUG
      if let locationForTesting { return locationForTesting() }
#endif
      return inputSession.mouseLocation {
          CGEvent(source: mouseEventSource)?.location ?? CGEvent(source: nil)?.location
      }
  }

  private func clampMouseLocation(
      _ location: CGPoint,
      screenId: Int? = nil,
      screenBounds: CGRect? = nil
  ) -> CGPoint {
      let bounds: CGRect?
      if let screenBounds {
          bounds = screenBounds
      } else if let id = screenId ?? currentDisplayId {
          bounds = displayBounds(id)
      } else {
          bounds = nil
      }
      guard let bounds else {
          return location
      }
      return MacDisplayCoordinateMapper.clamp(location, to: bounds) ?? location
  }

  @discardableResult
  private func postMouse(
      button: CGMouseButton,
      type: CGEventType,
      location rawLocation: CGPoint,
      previousLocation: CGPoint,
      clickCount: Int64,
      screenId: Int? = nil,
      screenBounds: CGRect? = nil
  ) -> Bool {
      let location = clampMouseLocation(
          rawLocation,
          screenId: screenId,
          screenBounds: screenBounds
      )
#if DEBUG
      if let postForTesting {
          postForTesting(type, location, clickCount)
          return true
      }
#endif
      let event = CGEvent(
          mouseEventSource: mouseEventSource,
          mouseType: type,
          mouseCursorPosition: location,
          mouseButton: button
      )

      event?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
      event?.setIntegerValueField(.mouseEventClickState, value: clickCount)
      event?.setDoubleValueField(.mouseEventDeltaX, value: Double(rawLocation.x - previousLocation.x))
      event?.setDoubleValueField(.mouseEventDeltaY, value: Double(rawLocation.y - previousLocation.y))
      event?.post(tap: .cghidEventTap)

      // Mirrors Sunshine: some macOS apps only observe the cursor position
      // correctly when the hardware cursor is warped after a synthetic event.
      let result = CGWarpMouseCursorPosition(location)
      return event != nil && result == .success
  }

  @discardableResult
  func performMouseMoveAbsl(x: Double, y: Double, screenId: Int) -> Int32 {
      guard let bounds = displayBounds(screenId) else {
          return 0
      }
      currentDisplayId = screenId

      guard let location = MacDisplayCoordinateMapper.absolutePoint(
          xPercent: x,
          yPercent: y,
          bounds: bounds
      ) else {
          return 0
      }

      let injectedMove = injectedMouseMoveEvent()
      let previousLocation = currentMouseLocation() ?? location
      let posted = postMouse(
          button: injectedMove.button,
          type: injectedMove.type,
          location: location,
          previousLocation: previousLocation,
          clickCount: 0,
          screenId: screenId,
          screenBounds: bounds
      )
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
      didMove?()
#endif
      return posted ? 1 : -1
  }

  func performMouseMoveRelative(dx: Double, dy: Double, screenId: Int) {
      guard let bounds = displayBounds(screenId) else {
          return
      }
      currentDisplayId = screenId

      if let currentMouseLocation = currentMouseLocation() {
          // Calculate new position based on dx and dy
          let newX = currentMouseLocation.x + CGFloat(dx)
          let newY = currentMouseLocation.y + CGFloat(dy)
          let injectedMove = injectedMouseMoveEvent()
          postMouse(
              button: injectedMove.button,
              type: injectedMove.type,
              location: CGPoint(x: newX, y: newY),
              previousLocation: currentMouseLocation,
              clickCount: 0,
              screenId: screenId,
              screenBounds: bounds
          )
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
          didMove?()
#endif
      }
  }

  func shutdown() {
      // Only end this injector's drags. Do not infer ownership from NSEvent.
      for button in injectedMouseButtonIds.sorted() {
          performMouseButton(buttonId: button, isDown: false)
      }
  }

  @discardableResult
  func performMouseButton(buttonId: Int, isDown: Bool, screenId: Int? = nil) -> CGPoint? {
      if let screenId {
          if isDown && displayBounds(screenId) == nil { return nil }
          currentDisplayId = screenId
      }
      guard let mouseButton = mouseButton(for: buttonId),
            let mouseEventType = mouseButtonEventType(buttonId: buttonId, isDown: isDown) else {
          return nil
      }

      // 获取当前鼠标位置
      if let currentLocation = currentMouseLocation() {
          let clickCount = mouseClickCount(buttonId: buttonId, isDown: isDown, location: currentLocation)
          updateInjectedMouseButtonState(buttonId: buttonId, isDown: isDown)
          postMouse(
              button: mouseButton,
              type: mouseEventType,
              location: currentLocation,
              previousLocation: currentLocation,
              clickCount: clickCount
          )
          updateMouseClickStateAfterPost(buttonId: buttonId, isDown: isDown, location: currentLocation, clickCount: clickCount)
          return currentLocation
      } else {
          if !isDown {
              updateInjectedMouseButtonState(buttonId: buttonId, isDown: false)
          }
          return nil
      }
  }

  private func mouseClickCount(buttonId: Int, isDown: Bool, location: CGPoint) -> Int64 {
      if !isDown {
          if activeMouseButtonId == buttonId {
              return activeMouseClickCount
          }
          return 1
      }

      let now = Date().timeIntervalSince1970
      let interval = hostDoubleClickInterval ?? NSEvent.doubleClickInterval
      let sameButton = lastMouseClickButtonId == buttonId
      let closeEnough = lastMouseClickLocation.map {
          hypot(location.x - $0.x, location.y - $0.y) <= maxDoubleClickDistance
      } ?? false
      let withinInterval = now - lastMouseClickTime <= interval

      let nextClickCount: Int64
      if sameButton && closeEnough && withinInterval {
          nextClickCount = min(lastMouseClickCount + 1, 3)
      } else {
          nextClickCount = 1
      }
      activeMouseButtonId = buttonId
      activeMouseClickCount = nextClickCount
      return nextClickCount
  }

  private func updateMouseClickStateAfterPost(buttonId: Int, isDown: Bool, location: CGPoint, clickCount: Int64) {
      guard !isDown else { return }
      lastMouseClickButtonId = buttonId
      lastMouseClickTime = Date().timeIntervalSince1970
      lastMouseClickLocation = location
      lastMouseClickCount = clickCount
      if activeMouseButtonId == buttonId {
          activeMouseButtonId = nil
          activeMouseClickCount = 1
      }
  }

  func performMouseMoveToWindowPosition(percentx: Double, percenty: Double) {
      // Get the current Flutter app's main window
      guard let mainWindow = NSApplication.shared.mainWindow ?? NSApplication.shared.windows.first else {
          print("Failed to get Flutter main window")
          return
      }

      // Get the window's content area (excluding title bar and decorations)
      let contentRect = mainWindow.contentView?.bounds ?? mainWindow.frame
      let windowFrame = mainWindow.frame

      // Calculate the content area position on screen
      // Convert from window coordinates to screen coordinates
      let contentOriginInWindow = mainWindow.contentView?.frame.origin ?? CGPoint.zero
      let contentOriginInScreen = CGPoint(
          x: windowFrame.origin.x + contentOriginInWindow.x,
          y: windowFrame.origin.y + contentOriginInWindow.y
      )

      // Calculate target position based on percentages within the content area
      let targetX = contentOriginInScreen.x + (percentx * contentRect.width)

      // For Y coordinate: NSWindow uses bottom-left origin, but percentages should work top-to-bottom
      // So percenty=0 should be top of content area, percenty=1 should be bottom
      // We need to convert from window coordinates (bottom-left origin) to screen coordinates (top-left origin)
      let screenHeight = NSScreen.main?.frame.height ?? 0
      let windowBottomInScreen = screenHeight - windowFrame.origin.y
      let contentTopInScreen = windowBottomInScreen - contentRect.height
      let targetY = contentTopInScreen + (percenty * contentRect.height)

      // Get current mouse button state to maintain drag behavior
      var eventType: CGEventType = .mouseMoved
      let pressedButtons = NSEvent.pressedMouseButtons
      if pressedButtons & (1 << 0) != 0 {
          eventType = .leftMouseDragged
      } else if pressedButtons & (1 << 1) != 0 {
          eventType = .rightMouseDragged
      }

      // Create and post the mouse move event
      let moveEvent = CGEvent(mouseEventSource: nil,
                             mouseType: eventType,
                             mouseCursorPosition: CGPoint(x: targetX, y: targetY),
                             mouseButton: .left)
      moveEvent?.post(tap: .cghidEventTap)
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
      didMove?()
#endif
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "mouseMoveA":
      if let args = call.arguments as? [String: Any],
        let percentX = args["x"] as? Double,
        let percentY = args["y"] as? Double,
        let screenId = args["screenId"] as? Int {
        // 调用鼠标移动函数
        performMouseMoveAbsl(x: percentX, y: percentY, screenId:screenId)
        result(nil) // 表示成功执行，不返回值
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for MouseMove ABSL", details: nil))
      }
    case "mouseMoveR":
      if let args = call.arguments as? [String: Any],
        let percentX = args["x"] as? Double,
        let percentY = args["y"] as? Double,
        let screenId = args["screenId"] as? Int {
        // 调用鼠标移动函数
        performMouseMoveRelative(dx: percentX, dy: percentY, screenId:screenId)
        result(nil) // 表示成功执行，不返回值
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for MouseMove Relative", details: nil))
      }
    case "mousePress":
      if let args = call.arguments as? [String: Any],
        let buttonId = args["buttonId"] as? Int,
        let isDown = args["isDown"] as? Bool {
        // 调用鼠标移动函数
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
        let pointerLocation = inputSession == .desktop ? currentMouseLocation() : nil
#endif
        performMouseButton(buttonId: buttonId, isDown: isDown)
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
        if inputSession == .desktop && buttonId == 1 && !isDown {
          didReleaseLeft?(args["editFocusRequestId"] as? Int, pointerLocation)
        }
#endif
        result(nil) // 表示成功执行，不返回值
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for Mouse Press", details: nil))
      }
    case "mouseMoveToWindowPosition":
      if let args = call.arguments as? [String: Any],
        let percentX = args["x"] as? Double,
        let percentY = args["y"] as? Double {
        // 调用鼠标移动到窗口位置函数
        performMouseMoveToWindowPosition(percentx: percentX, percenty: percentY)
        result(nil) // 表示成功执行，不返回值
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for mouseMoveToWindowPosition", details: nil))
      }
    default: result(FlutterMethodNotImplemented)
    }
  }
}
