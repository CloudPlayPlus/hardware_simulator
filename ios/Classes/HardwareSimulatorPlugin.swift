import Flutter
import UIKit

protocol IOSInputSession: AnyObject {
    var isMouseConnected: Bool { get }
    func setLocked(_ enabled: Bool)
    func stop()
}

public final class HardwareSimulatorPlugin: NSObject, FlutterPlugin {
    private var input: IOSInputSession?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "hardware_simulator", binaryMessenger: registrar.messenger())
        let instance = HardwareSimulatorPlugin()
        if #available(iOS 14.0, *) {
            instance.input = IOSMouseMonitor(channel: channel, controller: registrar.viewController as? FlutterViewController)
        }
        registrar.publish(instance)
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getPlatformVersion":
            result("iOS " + UIDevice.current.systemVersion)
        case "isMouseConnected":
            result(input?.isMouseConnected ?? false)
        case "addCursorMoved", "addCursorButton", "addCursorScroll":
            result(nil)
        case "lockCursor", "unlockCursor":
            input?.setLocked(call.method == "lockCursor")
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        input?.stop()
        input = nil
    }

    deinit { input?.stop() }
}
