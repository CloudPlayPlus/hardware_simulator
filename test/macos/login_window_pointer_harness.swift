import CoreGraphics

@main
struct LoginWindowPointerTests {
  static func main() {
    let login = MacInputSession.loginWindow
    precondition(login.mouseState == .combinedSessionState)
    precondition(login.keyboardState == .combinedSessionState)
    precondition(MacInputSession.desktop.mouseState == .hidSystemState)
    precondition(MacInputSession.desktop.keyboardState == .privateState)

    func convert(
      _ x: CGFloat, _ y: CGFloat,
      _ bounds: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900)
    ) -> CGPoint? {
      MacInputSession.quartzPoint(from: CGPoint(x: x, y: y), mainBounds: bounds)
    }
    precondition(convert(720.5, 300.25) == CGPoint(x: 720.5, y: 599.75))
    precondition(convert(0, 900) == .zero)
    precondition(convert(-24, 930) == CGPoint(x: -24, y: -30))
    precondition(convert(1750, -100) == CGPoint(x: 1750, y: 1000))
    precondition(convert(.nan, 0) == nil && convert(0, .infinity) == nil)
    precondition(convert(1, 2, .zero) == nil && convert(1, 2, .null) == nil)
    precondition(convert(1, 2, .infinite) == nil)

    let desktopPoint = CGPoint(x: 3, y: 7)
    precondition(MacInputSession.desktop.mouseLocation { desktopPoint } == desktopPoint)
    _ = login.mouseLocation {
      fatalError("LoginWindow must never create an empty event, even as a fallback")
    }
    print("Login window pointer tests passed")
  }
}
