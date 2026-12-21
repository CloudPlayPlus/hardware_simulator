// 多只鼠标共用一套远端按键；仅最后一只松开或断开时发送抬起。
struct IOSMouseCapture {
    private var buttons: [ObjectIdentifier: Set<Int>] = [:]

    // UIKit 悬停和 GameController 枚举是独立信号，首连时顺序不确定。
    var receivedHover = false

    mutating func recordHover() -> Bool {
        guard requested else { return false }
        receivedHover = true
        return true
    }

    var requested = false {
        didSet {
            // 失焦和退出时，Viewer 已统一释放远端按键。
            if !requested {
                buttons.removeAll()
                receivedHover = false
            }
        }
    }

    var hasMouse: Bool { requested && !buttons.isEmpty }

    mutating func connect(_ id: ObjectIdentifier) {
        guard requested, buttons[id] == nil else { return }
        buttons[id] = []
    }

    func accepts(_ id: ObjectIdentifier) -> Bool {
        requested && buttons[id] != nil
    }

    mutating func update(_ id: ObjectIdentifier, button: Int, pressed: Bool) -> Bool {
        guard accepts(id) else { return false }
        let wasDown = isDown(button)
        if pressed {
            buttons[id]?.insert(button)
        } else {
            buttons[id]?.remove(button)
        }
        return wasDown != isDown(button)
    }

    mutating func disconnect(_ id: ObjectIdentifier) -> [Int] {
        let held = buttons.removeValue(forKey: id) ?? []
        if buttons.isEmpty { receivedHover = false }
        return held.filter { !isDown($0) }.sorted()
    }

    private func isDown(_ button: Int) -> Bool {
        buttons.values.contains { $0.contains(button) }
    }

    static func scroll(x: Float, y: Float) -> (dx: Double, dy: Double) {
        (Double(x), -Double(y))
    }

    static func padScroll(x: Float, y: Float) -> (dx: Double, dy: Double) {
        (-Double(y), -Double(x))
    }
}
