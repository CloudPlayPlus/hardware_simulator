import Flutter
import ObjectiveC
import UIKit

@available(iOS 14.0, *)
final class IOSImmersiveMode {
    private weak var host: FlutterViewController?
    private weak var active: HomeIndicatorAwareFlutterViewController?

    init(controller: FlutterViewController?) {
        host = controller
    }

    func lock(pointer: Bool) -> UIView? {
        guard let controller = host ?? findController() else { return nil }
        if active !== controller {
            unlock()
            object_setClass(controller, HomeIndicatorAwareFlutterViewController.self)
            active = controller as? HomeIndicatorAwareFlutterViewController
        }
        active?.update(locked: true, pointer: pointer)
        return controller.view
    }

    func unlock() {
        active?.update(locked: false, pointer: false)
        active = nil
    }

    private func findController() -> FlutterViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController,
               let controller = findController(in: root) { return controller }
        }
        return nil
    }

    private func findController(in root: UIViewController) -> FlutterViewController? {
        if let controller = root as? FlutterViewController { return controller }
        for child in root.children {
            if let controller = findController(in: child) { return controller }
        }
        return root.presentedViewController.flatMap { findController(in: $0) }
    }
}

// object_setClass 不分配额外实例空间。状态随控制器保存，避免多个窗口共用锁定标志。
@available(iOS 14.0, *)
private class HomeIndicatorAwareFlutterViewController: FlutterViewController {
    private static var modeKey: UInt8 = 0

    private var pointerLock: Bool? {
        objc_getAssociatedObject(self, &Self.modeKey) as? Bool
    }

    func update(locked: Bool, pointer: Bool) {
        let mode: Bool? = locked ? pointer : nil
        guard mode != pointerLock else { return }
        objc_setAssociatedObject(self, &Self.modeKey, mode, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        setNeedsUpdateOfPrefersPointerLocked()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }

    // 保留原有 Home Indicator 取反逻辑。
    override var prefersHomeIndicatorAutoHidden: Bool { pointerLock == nil }
    override var prefersPointerLocked: Bool { pointerLock == true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        pointerLock == nil ? [] : .all
    }

    private func filtered(_ touches: Set<UITouch>) -> Bool {
        prefersPointerLocked && touches.first?.type == .indirectPointer
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !filtered(touches) { super.touchesBegan(touches, with: event) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !filtered(touches) { super.touchesMoved(touches, with: event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !filtered(touches) { super.touchesEnded(touches, with: event) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !filtered(touches) { super.touchesCancelled(touches, with: event) }
    }
}
