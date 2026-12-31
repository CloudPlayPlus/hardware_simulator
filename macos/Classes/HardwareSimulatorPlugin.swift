import Cocoa
import FlutterMacOS

public class HardwareSimulatorPlugin: NSObject, FlutterPlugin {
  private static let registeredInstances =
    NSHashTable<HardwareSimulatorPlugin>.weakObjects()
  private var methodChannel: FlutterMethodChannel?
  let router: MethodCallRouter

  override convenience init() {
    self.init(session: .desktop)
  }

  init(session: MacInputSession) {
    router = MethodCallRouter(session: session)
    super.init()
  }

#if DEBUG
  static func resetRegisteredInstancesForTesting() {
    registeredInstances.removeAllObjects()
  }

  static func registerInstanceForTesting(_ instance: HardwareSimulatorPlugin) {
    registeredInstances.add(instance)
  }
#endif

  public static func register(with registrar: FlutterPluginRegistrar) {
    register(with: registrar, session: .desktop)
  }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  public static func registerForLoginWindow(with registrar: FlutterPluginRegistrar) {
    register(with: registrar, session: .loginWindow)
  }
#endif

  private static func register(with registrar: FlutterPluginRegistrar, session: MacInputSession) {
    let channel = FlutterMethodChannel(name: "hardware_simulator", binaryMessenger: registrar.messenger)
    let instance = HardwareSimulatorPlugin(session: session)
    registeredInstances.add(instance)
    instance.methodChannel = channel
    instance.router.register(with: registrar, channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    router.handle(call, result: result)
  }

  public static func performMacOSTextInput(_ text: String) -> Bool {
    MacTextInput.performMacOSTextInput(text)
  }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  // RemoteApp 在主线程同步核验落点，不改变桌面串流的光标订阅或历史采样。
  public static func windowCursorVisible(_ cursor: NSCursor?) -> Bool? {
    guard Thread.isMainThread, let monitor = registeredInstances.allObjects.first?.router.cursor,
          let visible = monitor.currentWindowServerCursorVisibility() else { return nil }
    if !visible { return false }
    guard let cursor else { return nil }
    return CursorMonitor.cursorImageIsFullyTransparent(cursor.image).map { !$0 }
  }

  public enum StreamDisplayChange {
    case foldPixels(Int, Int)
    case desktopMode(CGDisplayMode)
  }

  // 仅在主线程读取注册表。在串行队列执行闭包，和创建、移除共享屏幕所有权。
  // nil 表示不属于本插件，折叠切换绝不降级到物理屏。
  public static func streamDisplayUpdater() -> (UInt32, StreamDisplayChange) -> Bool? {
    VirtualDisplayManager.streamDisplayUpdater(registeredInstances.allObjects.map { $0.router.displays })
  }
#endif

  public static func macKeyCode(forWindowsKey code: Int) -> CGKeyCode? {
    MacKeyMap.macKeyCode(forWindowsKey: code)
  }

  public static func postKey(source: CGEventSource?, macKeyCode: CGKeyCode,
                             isDown: Bool, flags: CGEventFlags, isRepeat: Bool) -> Bool {
    MacKeyboardEvents.postKey(source: source, macKeyCode: macKeyCode,
                              isDown: isDown, flags: flags, isRepeat: isRepeat)
  }

  public static func keyboardFlagsForPressedKeyCodes(
    _ codes: [CGKeyCode], capsLockEnabled: Bool = false
  ) -> CGEventFlags {
    MacKeyboardEvents.keyboardFlagsForPressedKeyCodes(codes, capsLockEnabled: capsLockEnabled)
  }

  static func capsLockFlagsForKeyEvent(
    currentFlags: CGEventFlags, isDown: Bool, capsLockEnabled: Bool? = nil
  ) -> CGEventFlags? {
    MacKeyboardEvents.capsLockFlagsForKeyEvent(currentFlags: currentFlags,
        isDown: isDown, capsLockEnabled: capsLockEnabled)
  }

  static func nativeTrackpadPointDelta(_ logicalDelta: Double) -> Int32? {
    ScrollInjector.nativeTrackpadPointDelta(logicalDelta)
  }

  public static func screenCaptureCursorSeedDidChange() {
    DispatchQueue.main.async {
      for instance in registeredInstances.allObjects {
        instance.router.cursor.handleScreenCaptureCursorSeedChanged()
      }
    }
  }

  public static func screenCaptureCursorSeedProducerDidChange(_ active: Bool) {
    DispatchQueue.main.async {
      for instance in registeredInstances.allObjects {
        instance.router.cursor.cursorSeedProducerActive = active
      }
    }
  }
}
