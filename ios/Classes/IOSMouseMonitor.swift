import Flutter
import GameController
import UIKit

@available(iOS 14.0, *)
final class IOSMouseMonitor: NSObject, IOSInputSession {
    private let channel: FlutterMethodChannel
    private let immersive: IOSImmersiveMode
    private let isPhone = !ProcessInfo.processInfo.isiOSAppOnMac && UIDevice.current.userInterfaceIdiom == .phone
    private var capture = IOSMouseCapture()
    private var observers: [NSObjectProtocol] = []
    private var hover: UIHoverGestureRecognizer?
    // 系统可能在重连时复用同一个 GCMouseInput。旧回调只弱引用本次绑定。
    private final class Binding {
        let input: GCMouseInput
        init(_ input: GCMouseInput) { self.input = input }
    }
    private var inputs: [ObjectIdentifier: Binding] = [:]

    var isMouseConnected: Bool { !GCMouse.mice().isEmpty }

    init(channel: FlutterMethodChannel, controller: FlutterViewController?) {
        self.channel = channel
        immersive = IOSImmersiveMode(controller: controller)
        super.init()
        if isPhone {
            _ = GCMouse.mice()
        } else {
            // iPad 全程监听，锁定只改变 UIKit 指针和系统手势。
            startTracking()
        }
    }

    func setLocked(_ enabled: Bool) {
        if enabled {
            let view = immersive.lock(pointer: !isPhone)
            if isPhone {
                if let view = view, hover?.view !== view {
                    removeHover()
                    let recognizer = UIHoverGestureRecognizer(target: self, action: #selector(trackPointer(_:)))
                    recognizer.cancelsTouchesInView = false
                    view.addGestureRecognizer(recognizer)
                    hover = recognizer
                }
                startTracking()
            }
        } else {
            immersive.unlock()
            if isPhone { stopTracking() }
        }
        if isPhone { publishPhoneState() }
    }

    func stop() {
        stopTracking()
        immersive.unlock()
    }

    private func startTracking() {
        if !capture.requested {
            capture.requested = true
            var names: [Notification.Name] = [.GCMouseDidConnect, .GCMouseDidDisconnect]
            if isPhone {
                names.append(.GCMouseDidBecomeCurrent)
                observe(UIAccessibility.assistiveTouchStatusDidChangeNotification) { monitor, _ in
                    monitor.capture.receivedHover = false
                    monitor.publishPhoneState()
                }
            }
            for name in names {
                observe(name) { monitor, note in
                    guard let mouse = note.object as? GCMouse else { return }
                    if note.name == .GCMouseDidDisconnect {
                        monitor.disconnect(ObjectIdentifier(mouse))
                    } else {
                        monitor.connect(mouse)
                    }
                    if monitor.isPhone { monitor.publishPhoneState() }
                }
            }
        }
        for mouse in GCMouse.mice() { connect(mouse) }
        if isPhone, let current = GCMouse.current, inputs[ObjectIdentifier(current)] == nil {
            connect(current)
        }
    }

    private func observe(_ name: Notification.Name, handler: @escaping (IOSMouseMonitor, Notification) -> Void) {
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] note in
            guard let self = self, self.capture.requested else { return }
            handler(self, note)
        }
        observers.append(token)
    }

    private func stopTracking() {
        // Viewer 在退出时统一释放按键，避免此处重复发送抬起。
        capture.requested = false
        removeHover()
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        for binding in inputs.values { clearHandlers(binding.input) }
        inputs.removeAll()
    }

    private func removeHover() {
        if let hover = hover { hover.view?.removeGestureRecognizer(hover) }
        hover = nil
    }

    @objc private func trackPointer(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer === hover, recognizer.state == .began || recognizer.state == .changed,
              capture.recordHover() else { return }
        let point = recognizer.location(in: recognizer.view)
        channel.invokeMethod("onIPhoneMousePosition", arguments: ["x": Double(point.x), "y": Double(point.y)])
    }

    private func publishPhoneState() {
        channel.invokeMethod("onIPhoneMouseChanged", arguments: [
            "available": capture.hasMouse || capture.receivedHover,
            "assistive": capture.receivedHover || (capture.hasMouse && UIAccessibility.isAssistiveTouchRunning)
        ])
    }

    private func buttons(_ input: GCMouseInput) -> [GCControllerButtonInput?] {
        var buttons: [GCControllerButtonInput?] = [input.leftButton, input.middleButton, input.rightButton]
        if isPhone, let auxiliary = input.auxiliaryButtons {
            buttons.append(contentsOf: auxiliary.prefix(2).map { Optional($0) })
        }
        return buttons
    }

    private func connect(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        let id = ObjectIdentifier(mouse)
        if let previous = inputs[id] { clearHandlers(previous.input) }
        let binding = Binding(input)
        inputs[id] = binding
        capture.connect(id)
        mouse.handlerQueue = .main
        input.mouseMovedHandler = { [weak self, weak binding] _, dx, dy in
            guard let self = self, binding != nil, !self.isPhone || dx != 0 || dy != 0 else { return }
            self.channel.invokeMethod("onCursorMoved", arguments: ["dx": Double(dx), "dy": -Double(dy)])
        }
        for (index, button) in buttons(input).enumerated() {
            let number = index + 1
            button?.pressedChangedHandler = { [weak self, weak binding] _, _, pressed in
                guard let self = self, binding != nil,
                      self.capture.update(id, button: number, pressed: pressed) else { return }
                self.sendButton(number, pressed: pressed)
            }
        }
        if isPhone {
            input.scroll.valueChangedHandler = { [weak self, weak binding] _, x, y in
                guard let self = self, binding != nil, x != 0 || y != 0 else { return }
                self.scroll(IOSMouseCapture.scroll(x: x, y: y))
            }
        } else {
            // iPad 的两根轴分别回调，保留原有轴交换和符号。
            input.scroll.yAxis.valueChangedHandler = { [weak self, weak binding] _, value in
                guard let self = self, binding != nil else { return }
                self.scroll(IOSMouseCapture.padScroll(x: 0, y: value))
            }
            input.scroll.xAxis.valueChangedHandler = { [weak self, weak binding] _, value in
                guard let self = self, binding != nil else { return }
                self.scroll(IOSMouseCapture.padScroll(x: value, y: 0))
            }
        }
    }

    private func scroll(_ delta: (dx: Double, dy: Double)) {
        channel.invokeMethod("onCursorScroll", arguments: ["dx": delta.dx, "dy": delta.dy])
    }

    private func sendButton(_ number: Int, pressed: Bool) {
        channel.invokeMethod("onCursorButton", arguments: ["buttonId": number, "isDown": pressed])
    }

    private func disconnect(_ id: ObjectIdentifier) {
        if let binding = inputs.removeValue(forKey: id) { clearHandlers(binding.input) }
        for button in capture.disconnect(id) { sendButton(button, pressed: false) }
    }

    private func clearHandlers(_ input: GCMouseInput) {
        input.mouseMovedHandler = nil
        for button in buttons(input) { button?.pressedChangedHandler = nil }
        if isPhone {
            input.scroll.valueChangedHandler = nil
        } else {
            input.scroll.yAxis.valueChangedHandler = nil
            input.scroll.xAxis.valueChangedHandler = nil
        }
    }
}
