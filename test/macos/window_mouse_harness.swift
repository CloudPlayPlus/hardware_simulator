import Cocoa

// 不向真实桌面注入。验证最终交给 Quartz 的事件、按键归属和取消位置。
@main
struct WindowMouseTests {
  static func main() {
    let point = CGPoint(x: -40, y: 80)
    let current = CGPoint(x: 62, y: 81)
    let mouse = MacWindowMouse()
    var events: [CGEvent] = []
    var warps: [CGPoint] = []
    mouse.warp = { warps.append($0) }
    mouse.post = { events.append($0) }
    mouse.location = { current }
    mouse.pressed = { 0 }
    func send(_ kind: Int, delta: Int = 0) {
      mouse.send(kind: kind, at: point, delta: delta, flags: .maskShift)
    }
    send(0x202)
    send(0x201)
    send(0x201)
    send(0x200)
    send(0x202)
    send(0x203)
    send(0x202)
    precondition(events.map(\.type) == [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                       .leftMouseDown, .leftMouseUp])
    precondition(events.allSatisfy { $0.location == point && $0.flags.contains(.maskShift) })
    precondition(events.suffix(2).allSatisfy { $0.getIntegerValueField(.mouseEventClickState) == 2 })
    events.removeAll()
    for (down, type) in [(0x204, CGEventType.rightMouseDown), (0x207, .otherMouseDown)] {
      send(down)
      send(down + 1)
      send(down + 2)
      send(down + 1)
      precondition(events.count == 4 && events[2].type == type)
      precondition(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
      events.removeAll()
    }
    mouse.pressed = { 1 }
    send(0x201)
    send(0x200)
    mouse.cancel()
    precondition(events.isEmpty)
    mouse.pressed = { 0 }
    send(0x204)
    send(0x200)
    mouse.cancel()
    mouse.cancel()
    send(0x205)
    precondition(events.map(\.type) == [.rightMouseDown, .rightMouseDragged, .rightMouseUp])
    precondition(events.last?.location == current)
    events.removeAll()
    send(0x207)
    send(0x208)
    send(0x20a, delta: 1201)
    send(0x20a, delta: -120)
    send(0x200)
    precondition(events.map(\.type) == [.otherMouseDown, .otherMouseUp, .scrollWheel, .mouseMoved])
    precondition(events[0].getIntegerValueField(.mouseEventButtonNumber) == 2)
    precondition(events[2].location == point)
    precondition(warps == [point, point, point])

    events.removeAll()
    warps.removeAll()
    mouse.send(kind: 0x200, at: current, delta: 0, flags: [], relative: CGPoint(x: 8, y: -3))
    send(0x204)
    precondition(mouse.hasHeldButtons)
    mouse.send(kind: 0x200, at: current, delta: 0, flags: .maskShift, relative: CGPoint(x: -32767, y: 1))
    mouse.cancel()
    precondition(!mouse.hasHeldButtons)
    precondition(events.map(\.type) == [.mouseMoved, .rightMouseDown, .rightMouseDragged, .rightMouseUp])
    precondition(events[0].location == current && events[2].location == current)
    precondition(events[0].getIntegerValueField(.mouseEventDeltaX) == 8)
    precondition(events[0].getIntegerValueField(.mouseEventDeltaY) == -3)
    precondition(events[2].getIntegerValueField(.mouseEventDeltaX) == -32767)
    precondition(events[2].flags.contains(.maskShift))
    mouse.pressed = { 1 }
    mouse.send(kind: 0x200, at: current, delta: 0, flags: [], relative: CGPoint(x: 1, y: 0))
    precondition(events.count == 4 && warps.isEmpty)
  }
}
