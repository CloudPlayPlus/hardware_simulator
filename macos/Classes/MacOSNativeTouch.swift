import Foundation
import CoreGraphics
import IOKit
import Darwin

/// 只在私有串行队列上使用；设备和触点均归单个远程会话所有。
final class MacOSNativeTouch {
  private typealias Create = @convention(c) (CFAllocator?, CFDictionary, UInt32) -> Unmanaged<CFTypeRef>?
  private typealias CopyService = @convention(c) (CFTypeRef) -> io_service_t
  private typealias Post = @convention(c) (CFTypeRef, UInt64, UnsafePointer<UInt8>, CFIndex) -> IOReturn
  private typealias DisplayUUID = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFUUID>?
  private let device: CFTypeRef
  private let post: Post
  let display: CGDirectDisplayID
  private var contacts = MacOSTouchContacts()

  private init(device: CFTypeRef, post: @escaping Post, display: CGDirectDisplayID) {
    self.device = device
    self.post = post
    self.display = display
  }

  static func create(display: CGDirectDisplayID) -> MacOSNativeTouch? {
    // 26 及以下不能创建探针或虚拟设备，也不请求额外系统权限。
    guard #available(macOS 27.0, *), CGPreflightPostEventAccess(), CGDisplayIsOnline(display) != 0 else { return nil }
    guard let io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL) else { return nil }
    defer { dlclose(io) }
    guard let core = dlopen("/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY | RTLD_LOCAL) else { return nil }
    defer { dlclose(core) }
    guard let createSymbol = dlsym(io, "IOHIDUserDeviceCreateWithProperties"),
          let serviceSymbol = dlsym(io, "IOHIDUserDeviceCopyService"),
          let postSymbol = dlsym(io, "IOHIDUserDeviceHandleReportWithTimeStamp"),
          let uuidSymbol = dlsym(core, "CGDisplayCreateUUIDFromDisplayID") else { return nil }
    let create = unsafeBitCast(createSymbol, to: Create.self)
    let copyService = unsafeBitCast(serviceSymbol, to: CopyService.self)
    let post = unsafeBitCast(postSymbol, to: Post.self)
    let uuidForDisplay = unsafeBitCast(uuidSymbol, to: DisplayUUID.self)
    guard let uuid = uuidForDisplay(display)?.takeRetainedValue() else { return nil }
    let properties: [String: Any] = [
      "ReportDescriptor": Data(MacOSTouchContacts.descriptor),
      "VendorID": 0xfffe, "ProductID": 0x4350,
      "Product": "CloudPlayPlus Touchscreen", "Transport": "Virtual",
      "displayUUID": CFUUIDCreateString(nil, uuid) as String,
      "CGDirectDisplayID": display, "DisplayIntegrated": true,
      "DigitizerCollectionDispatch": true,
    ]
    // 内核验证 entitlement/profile；普通签名包创建失败即回退鼠标。
    guard let device = create(nil, properties as CFDictionary, 0)?.takeRetainedValue() else { return nil }
    let service = copyService(device)
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    // 等待系统驱动，不能仅以创建 IOHIDUserDevice 成功宣布可用。
    for _ in 0..<100 {
      if eventServiceReady(service) {
        Thread.sleep(forTimeInterval: 0.15)
        return MacOSNativeTouch(device: device, post: post, display: display)
      }
      Thread.sleep(forTimeInterval: 0.01)
    }
    return nil
  }

  @available(macOS 27.0, *)
  private static func eventServiceReady(_ service: io_service_t) -> Bool {
    var iterator: io_iterator_t = 0
    guard IORegistryEntryCreateIterator(service, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return false }
    defer { IOObjectRelease(iterator) }
    while true {
      let entry = IOIteratorNext(iterator)
      if entry == 0 { return false }
      defer { IOObjectRelease(entry) }
      if IOObjectConformsTo(entry, "AppleUserHIDEventService") != 0 {
        var id: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS {
          let registered = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
          if registered != 0 { IOObjectRelease(registered); return true }
        }
      }
    }
  }

  func send(id: Int, x: Double, y: Double, phase: MacOSTouchPhase) -> Bool {
    guard CGDisplayIsOnline(display) != 0 else { return false }
    guard let report = contacts.update(id: id, x: x, y: y, phase: phase) else { return true }
    return submit(report)
  }

  @discardableResult
  func releaseAll() -> Bool {
    guard let report = contacts.releaseAll() else { return true }
    return submit(report)
  }

  private func submit(_ report: [UInt8]) -> Bool {
    report.withUnsafeBufferPointer { bytes in
      post(device, mach_absolute_time(), bytes.baseAddress!, bytes.count) == kIOReturnSuccess
    }
  }

  deinit { releaseAll() }
}
