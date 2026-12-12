import Flutter
import UIKit
import GameController
import ObjectiveC

class HomeIndicatorAwareFlutterViewController : FlutterViewController {
  static var hidingHomeIndicator: Bool = false
  static var lockCursor: Bool = false

  @available(iOS 11.0, *)
  override var prefersHomeIndicatorAutoHidden: Bool {
    return !HomeIndicatorAwareFlutterViewController.hidingHomeIndicator
  }

    
  @available(iOS 11.0, *)
  override var prefersPointerLocked: Bool {
    return HomeIndicatorAwareFlutterViewController.lockCursor
  }

  func setHidingHomeIndicator(newValue: Bool) {
    if (newValue != HomeIndicatorAwareFlutterViewController.hidingHomeIndicator) {
      HomeIndicatorAwareFlutterViewController.hidingHomeIndicator = newValue
      if #available(iOS 11.0, *) {
        if responds(to: #selector(setNeedsUpdateOfHomeIndicatorAutoHidden)) {
          setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
      } else {
        // Fallback on earlier versions: do nothing
      }
    }
  }
    
  func setLockCursor(newValue: Bool) {
    if (newValue != HomeIndicatorAwareFlutterViewController.lockCursor) {
        HomeIndicatorAwareFlutterViewController.lockCursor = newValue
        if #available(iOS 14.0, *) {
          if responds(to: #selector(setNeedsUpdateOfPrefersPointerLocked)) {
            setNeedsUpdateOfPrefersPointerLocked()
          }
        } else {
          // Fallback on earlier versions: do nothing
        }
    }
  }

  static var deferredEdges: UIRectEdge = []

  @available(iOS 11.0, *)
  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
    return HomeIndicatorAwareFlutterViewController.deferredEdges
  }

  func setDeferredEdges(newValue: UIRectEdge) {
    if (newValue != HomeIndicatorAwareFlutterViewController.deferredEdges) {
      HomeIndicatorAwareFlutterViewController.deferredEdges = newValue
      if #available(iOS 11.0, *) {
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
      } else {
        // Fallback on earlier versions: do nothing
      }
    }
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    if #available(iOS 13.4, *) {
      if let touch = touches.first, touch.type == .indirectPointer, HomeIndicatorAwareFlutterViewController.lockCursor {
        return
      }
    }
    super.touchesBegan(touches, with: event)
  }
  
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    if #available(iOS 13.4, *) {
      if let touch = touches.first, touch.type == .indirectPointer, HomeIndicatorAwareFlutterViewController.lockCursor {
        return
      }
    }
    super.touchesMoved(touches, with: event)
  }
  
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    if #available(iOS 13.4, *) {
      if let touch = touches.first, touch.type == .indirectPointer, HomeIndicatorAwareFlutterViewController.lockCursor {
        return
      }
    }
    super.touchesEnded(touches, with: event)
  }
  
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    if #available(iOS 13.4, *) {
      if let touch = touches.first, touch.type == .indirectPointer, HomeIndicatorAwareFlutterViewController.lockCursor {
        return
      }
    }
    super.touchesCancelled(touches, with: event)
  }
}

/* used for other mouse types when CGMouse does not work.
@available(iOS 13.4, *)
extension UIView: UIPointerInteractionDelegate {
    public func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        return nil; //UIPointerRegion(rect: bounds)
    }
    
    public func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        return UIPointerStyle.hidden()
    }
}
*/

public class HardwareSimulatorPlugin: NSObject, FlutterPlugin {
    private var channel: FlutterMethodChannel?
    private weak var flutterController: FlutterViewController?
    private var mouseObservers: [NSObjectProtocol] = []
    private let isPhone: Bool = {
        if #available(iOS 14.0, *), ProcessInfo.processInfo.isiOSAppOnMac { return false }
        return UIDevice.current.userInterfaceIdiom == .phone
    }()
    private var capture = IOSMouseCapture()
    private var phoneHover: UIGestureRecognizer?
    private var mouseConnectObserver: NSObjectProtocol?
    private var mouseDisconnectObserver: NSObjectProtocol?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "hardware_simulator", binaryMessenger: registrar.messenger())
        let instance = HardwareSimulatorPlugin()
        instance.channel = channel
        registrar.addMethodCallDelegate(instance, channel: channel)
        if instance.isPhone {
            instance.flutterController = registrar.viewController as? FlutterViewController
            if #available(iOS 14.0, *) { _ = GCMouse.mice() }
        } else {
            // iPadOS 沿用原有的全程监听和 UIKit 指针锁定。
            instance.startTrackingMouse()
        }
    }

    private func controller() -> HomeIndicatorAwareFlutterViewController? {
        let fvc: FlutterViewController?
        if isPhone, let viewer = flutterController {
            fvc = viewer
        } else if let root = UIApplication.shared.keyWindow?.rootViewController {
            fvc = findFlutterViewController(from: root)
        } else {
            return nil
        }
        guard let fvc = fvc else { return nil }
        if let controller = fvc as? HomeIndicatorAwareFlutterViewController { return controller }
        object_setClass(fvc, HomeIndicatorAwareFlutterViewController.self)
        return fvc as? HomeIndicatorAwareFlutterViewController
    }

    private func findFlutterViewController(from controller: UIViewController) -> FlutterViewController? {
      if let fvc = controller as? FlutterViewController {
        return fvc
      }
      for child in controller.children {
        if let fvc = findFlutterViewController(from: child) {
          return fvc
        }
      }
      if let presented = controller.presentedViewController,
         let fvc = findFlutterViewController(from: presented) {
        return fvc
      }
      return nil
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getPlatformVersion":
            result("iOS " + UIDevice.current.systemVersion)
        case "isMouseConnected":
            if #available(iOS 14.0, *) {
                return result(!GCMouse.mice().isEmpty)
            }
            result(false)
        case "addCursorMoved":
            result(nil)
        case "addCursorButton":
            result(nil)
        case "addCursorScroll":
            result(nil)
        case "lockCursor", "unlockCursor":
            if #available(iOS 14.0, *) {
                let enabled = call.method == "lockCursor"
                let viewer = controller()
                if isPhone {
                    setCapture(enabled, view: viewer?.view)
                } else {
                    viewer?.setLockCursor(newValue: enabled)
                }
                viewer?.setHidingHomeIndicator(newValue: enabled)
                viewer?.setDeferredEdges(newValue: enabled ? .all : [])
            }
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    deinit {
        for observer in mouseObservers { NotificationCenter.default.removeObserver(observer) }
    }

    @available(iOS 14.0, *)
    private func setCapture(_ enabled: Bool, view: UIView?) {
        capture.requested = enabled
        if let hover = phoneHover {
            hover.view?.removeGestureRecognizer(hover)
            phoneHover = nil
        }
        if enabled, let view = view {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(trackPhonePointer(_:)))
            hover.cancelsTouchesInView = false
            view.addGestureRecognizer(hover)
            phoneHover = hover
        }
        if enabled {
            if mouseObservers.isEmpty {
                mouseObservers.append(NotificationCenter.default.addObserver(
                    forName: UIAccessibility.assistiveTouchStatusDidChangeNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    self?.capture.receivedHover = false
                    self?.publishPhoneMouseState()
                })
                // 在鼠标成为当前设备时重新检查输入配置。
                for name in [Notification.Name.GCMouseDidConnect, .GCMouseDidBecomeCurrent, .GCMouseDidDisconnect] {
                    let token = NotificationCenter.default.addObserver(
                        forName: name, object: nil, queue: .main
                    ) { [weak self] note in
                        guard let self = self, self.capture.requested,
                              let mouse = note.object as? GCMouse else { return }
                        if note.name == .GCMouseDidDisconnect {
                            self.unregisterPhoneMouseCallbacks(mouse)
                        } else {
                            self.registerPhoneMouseCallbacks(mouse)
                        }
                        self.publishPhoneMouseState()
                    }
                    mouseObservers.append(token)
                }
            }
            for mouse in GCMouse.mice() { registerPhoneMouseCallbacks(mouse) }
            if let current = GCMouse.current, !capture.accepts(ObjectIdentifier(current)) {
                registerPhoneMouseCallbacks(current)
            }
        } else {
            for observer in mouseObservers { NotificationCenter.default.removeObserver(observer) }
            mouseObservers.removeAll()
            for mouse in GCMouse.mice() { unregisterPhoneMouseCallbacks(mouse) }
        }
        publishPhoneMouseState()
    }

    // 与检测器相同，直接获取辅助触控指针在 Flutter 视图中的逻辑点坐标。
    @available(iOS 14.0, *)
    @objc private func trackPhonePointer(_ hover: UIHoverGestureRecognizer) {
        guard hover === phoneHover,
              hover.state == .began || hover.state == .changed,
              capture.recordHover() else { return }
        let point = hover.location(in: hover.view)
        channel?.invokeMethod("onIPhoneMousePosition", arguments: [
            "x": Double(point.x), "y": Double(point.y)
        ])
    }

    private func publishPhoneMouseState() {
        channel?.invokeMethod("onIPhoneMouseChanged", arguments: [
            "available": capture.hasMouse || capture.receivedHover,
            "assistive": capture.receivedHover || (capture.hasMouse && UIAccessibility.isAssistiveTouchRunning)
        ])
    }

    private func sendButton(_ button: Int, pressed: Bool) {
        channel?.invokeMethod("onCursorButton", arguments: ["buttonId": button, "isDown": pressed])
    }

    @available(iOS 14.0, *)
    private func buttons(_ input: GCMouseInput) -> [GCControllerButtonInput?] {
        var result: [GCControllerButtonInput?] = [input.leftButton, input.middleButton, input.rightButton]
        if let auxiliary = input.auxiliaryButtons {
            result.append(contentsOf: auxiliary.prefix(2).map { Optional($0) })
        }
        return result
    }

    @available(iOS 14.0, *)
    private func registerPhoneMouseCallbacks(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        let id = ObjectIdentifier(mouse)
        capture.connect(id)
        mouse.handlerQueue = .main
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            guard let self = self, self.capture.accepts(id), dx != 0 || dy != 0 else { return }
            self.channel?.invokeMethod("onCursorMoved", arguments: ["dx": Double(dx), "dy": -Double(dy)])
        }

        for (index, button) in buttons(input).enumerated() {
            let buttonID = index + 1
            button?.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self = self, self.capture.update(id, button: buttonID, pressed: pressed) else { return }
                self.sendButton(buttonID, pressed: pressed)
            }
        }

        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            guard let self = self, self.capture.accepts(id), x != 0 || y != 0 else { return }
            let delta = IOSMouseCapture.scroll(x: x, y: y)
            self.channel?.invokeMethod("onCursorScroll", arguments: ["dx": delta.dx, "dy": delta.dy])
        }
    }

    @available(iOS 14.0, *)
    private func unregisterPhoneMouseCallbacks(_ mouse: GCMouse) {
        for button in capture.disconnect(ObjectIdentifier(mouse)) {
            sendButton(button, pressed: false)
        }
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = nil
        for button in buttons(input) { button?.pressedChangedHandler = nil }
        input.scroll.valueChangedHandler = nil
    }

    private func startTrackingMouse() {
        if #available(iOS 14.0, *) {
            mouseConnectObserver = NotificationCenter.default.addObserver(
                forName: .GCMouseDidConnect,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                if let mouse = notification.object as? GCMouse {
                    self?.registerMouseCallbacks(mouse)
                }
            }
            
            mouseDisconnectObserver = NotificationCenter.default.addObserver(
                forName: .GCMouseDidDisconnect,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                if let mouse = notification.object as? GCMouse {
                    self?.unregisterMouseCallbacks(mouse)
                }
            }
            
            for mouse in GCMouse.mice() {
                registerMouseCallbacks(mouse)
            }
        }
    }
    
    @available(iOS 14.0, *)
    private func registerMouseCallbacks(_ mouse: GCMouse) {
        guard let mouseInput = mouse.mouseInput else { return }
        
        mouseInput.mouseMovedHandler = { [weak self] mouse, deltaX, deltaY in
            guard let self = self else { return }
            self.channel?.invokeMethod("onCursorMoved", arguments: [
                "dx": deltaX,
                "dy": -deltaY
            ])
            return
        }
        
        mouseInput.leftButton.pressedChangedHandler = { [weak self] button, value, pressed in
            self?.channel?.invokeMethod("onCursorButton", arguments: [
                "buttonId": 1,  // 左键
                "isDown": pressed
            ])
        }
        
        mouseInput.middleButton?.pressedChangedHandler = { [weak self] button, value, pressed in
            self?.channel?.invokeMethod("onCursorButton", arguments: [
                "buttonId": 2,  // 中键
                "isDown": pressed
            ])
        }
        
        mouseInput.rightButton?.pressedChangedHandler = { [weak self] button, value, pressed in
            self?.channel?.invokeMethod("onCursorButton", arguments: [
                "buttonId": 3,  // 右键
                "isDown": pressed
            ])
        }
        
        mouseInput.scroll.yAxis.valueChangedHandler = { [weak self] axis, value in
            self?.channel?.invokeMethod("onCursorScroll", arguments: [
                "dx": -Double(value),
                "dy": 0
            ])
        }
        
        mouseInput.scroll.xAxis.valueChangedHandler = { [weak self] axis, value in
            self?.channel?.invokeMethod("onCursorScroll", arguments: [
                "dx": 0,
                "dy": -Double(value)
            ])
        }
    }
    
    @available(iOS 14.0, *)
    private func unregisterMouseCallbacks(_ mouse: GCMouse) {
        guard let mouseInput = mouse.mouseInput else { return }
        mouseInput.mouseMovedHandler = nil
        mouseInput.leftButton.pressedChangedHandler = nil
        mouseInput.middleButton?.pressedChangedHandler = nil
        mouseInput.rightButton?.pressedChangedHandler = nil
        mouseInput.scroll.yAxis.valueChangedHandler = nil
        mouseInput.scroll.xAxis.valueChangedHandler = nil
    }
}
