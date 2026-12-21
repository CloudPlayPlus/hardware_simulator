import AppKit

enum MacInputSession {
  case desktop, loginWindow

  // LoginWindow may block creating HID mouse events, and its private keyboard
  // source can be unavailable. Keep the desktop's existing device semantics.
  var mouseState: CGEventSourceStateID {
    self == .loginWindow ? .combinedSessionState : .hidSystemState
  }

  var keyboardState: CGEventSourceStateID {
    self == .loginWindow ? .combinedSessionState : .privateState
  }

  func mouseLocation(desktop: () -> CGPoint?) -> CGPoint? {
    guard self == .loginWindow else { return desktop() }
    // An empty CGEvent can block inside SkyLight in a LoginWindow session.
    // Never use the desktop fallback here, including during display changes.
    guard Thread.isMainThread else { return nil }
    let display = CGMainDisplayID()
    guard display != kCGNullDirectDisplay else { return nil }
    return Self.quartzPoint(from: NSEvent.mouseLocation, mainBounds: CGDisplayBounds(display))
  }

  static func quartzPoint(from point: CGPoint, mainBounds: CGRect) -> CGPoint? {
    // Both APIs use logical points. Keep coordinates outside the primary display.
    guard !mainBounds.isNull, !mainBounds.isEmpty, !mainBounds.isInfinite else { return nil }
    let y = mainBounds.maxY - point.y
    guard point.x.isFinite, y.isFinite else { return nil }
    return CGPoint(x: point.x, y: y)
  }
}
