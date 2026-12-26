import Cocoa

// 首次打开普通桌面时在主线程创建。独立于 Flutter 引擎，不持有 registrar 或 channel。
final class MacHostBackend: NSObject, CPPHostBackend {
  static let shared = MacHostBackend()
  private let displays = VirtualDisplayManager()
  private let capture = ViewerInputCapture()
  let mouse = MouseInjector(session: .desktop)
  let keyboard: KeyboardInjector
  let wheel = ScrollInjector(session: .desktop)
  private let lock = NSLock()
  private var releases: [Int32: CGPoint?] = [:]

  override init() {
    precondition(Thread.isMainThread)
    keyboard = KeyboardInjector(session: .desktop, layout: capture.layoutSnapshot)
    super.init()
    displays.startDisplayBoundsCache()
    mouse.displayBounds = { [displays] in displays.displayBounds(nativeDisplayId: $0) }
    mouse.hostDoubleClickInterval = NSEvent.doubleClickInterval
  }

  // 只缓存当前句柄最近一次松开时的位置，编辑焦点检查不能使用稍后的鼠标位置。
  func track(_ handle: Int32) {
    lock.lock()
    releases.updateValue(nil, forKey: handle)
    lock.unlock()
  }

  func forget(_ handle: Int32) {
    lock.lock()
    releases.removeValue(forKey: handle)
    lock.unlock()
  }

  func releasePoint(_ handle: Int32) -> CGPoint? {
    lock.lock()
    defer { lock.unlock() }
    return releases[handle] ?? nil
  }

  func moveAbsolute(_ x: Double, y: Double, display: UInt32) -> Int32 {
    mouse.performMouseMoveAbsl(x: x, y: y, screenId: Int(display))
  }

  func moveRelative(_ x: Double, y: Double, display: UInt32) {
    mouse.performMouseMoveRelative(dx: x, dy: y, screenId: Int(display))
  }

  func button(_ button: Int32, down: Bool, session: Int32, display: UInt32) {
    let point = mouse.performMouseButton(buttonId: Int(button), isDown: down,
                                        screenId: display == 0 && !down ? nil : Int(display))
    if button == 1 && !down {
      lock.lock()
      if releases.keys.contains(session) { releases.updateValue(point, forKey: session) }
      lock.unlock()
    }
  }

  func key(_ code: Int32, down: Bool) {
    keyboard.submitHostKey(code: Int(code), down: down)
  }

  func scroll(_ x: Double, y: Double, precise: Bool, phase: Int32, momentum: Bool) {
    guard abs(x) < 2147483648, abs(y) < 2147483648 else { return }
    if precise {
      let phases = ["none", "mayBegin", "began", "changed", "stationary", "ended", "cancelled"]
      wheel.performTrackpadScroll(dx: x, dy: y, phase: phases[Int(phase)], isMomentum: momentum)
    } else {
      wheel.performMouseScroll(dx: x, dy: y)
    }
  }

  // 设备表只在 Gamepads 工作线程访问，IOKit 回调只持有弱槽位订阅。
  private var pads: [Int32: AnyObject] = [:]
  private var nextDevice: Int32 = 0
  private let feedbackQueue = DispatchQueue(label: "com.cloudplayplus.host.hid-feedback")

  func createPad(_ rumble: @escaping (UInt8, UInt8) -> Void) -> Int32 {
#if canImport(CoreHID)
    if #available(macOS 10.15, *), nextDevice < .max,
       let pad = MacOSVirtualGamepad(queue: feedbackQueue, rumble: { low, high in
         rumble(UInt8(low / 257), UInt8(high / 257))
       }) {
      nextDevice += 1
      pads[nextDevice] = pad
      return nextDevice
    }
#endif
    return -1
  }

  func updatePad(_ device: Int32, buttons: UInt16, lt: UInt8, rt: UInt8,
                 lx: Int16, ly: Int16, rx: Int16, ry: Int16) -> Bool {
#if canImport(CoreHID)
    if #available(macOS 10.15, *), let pad = pads[device] as? MacOSVirtualGamepad {
      return pad.send(MacOSGamepadReport.encode(buttons: buttons, lt: lt, rt: rt,
                                              lx: lx, ly: ly, rx: rx, ry: ry))
    }
#endif
    return false
  }

  func removePad(_ device: Int32) -> Bool {
    pads.removeValue(forKey: device) != nil
  }
}
