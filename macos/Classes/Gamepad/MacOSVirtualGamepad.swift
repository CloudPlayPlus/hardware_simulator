import Foundation
import IOKit.hid

enum MacOSGamepadReport {
  // DS4 USB 输入 0x01：摇杆、方向帽、按钮、扳机。输出 0x05 用于双马达。
  static let descriptor = Data([
    0x05,1,0x09,5,0xa1,1,0x85,1,
    0x15,0,0x26,255,0,0x75,8,0x95,4,0x09,0x30,0x09,0x31,0x09,0x32,0x09,0x35,0x81,2,
    0x09,0x39,0x25,7,0x75,4,0x95,1,0x81,0x42,
    0x05,9,0x19,1,0x29,14,0x25,1,0x75,1,0x95,14,0x81,2,
    0x75,6,0x95,1,0x81,3,0x05,1,0x09,0x33,0x09,0x34,0x26,255,0,0x75,8,0x95,2,0x81,2,
    0x95,54,0x81,3,0x06,0,0xff,0x09,0x22,0x85,5,0x95,31,0x91,2,0xc0
  ])
  static func encode(_ snapshot: String) -> [UInt8]? {
    let fields = snapshot.split(separator: " ")
    guard fields.count == 7, let buttons = UInt16(fields[0]),
          let lt = UInt8(fields[1]), let rt = UInt8(fields[2]),
          let lx = Int16(fields[3]), let ly = Int16(fields[4]),
          let rx = Int16(fields[5]), let ry = Int16(fields[6]) else { return nil }
    return encode(buttons: buttons, lt: lt, rt: rt, lx: lx, ly: ly, rx: rx, ry: ry)
  }

  static func encode(buttons: UInt16, lt: UInt8, rt: UInt8, lx: Int16, ly: Int16,
                     rx: Int16, ry: Int16) -> [UInt8] {
    func bit(_ mask: UInt16) -> UInt8 { buttons & mask == 0 ? 0 : 1 }
    func axis(_ value: Int16, inverted: Bool = false) -> UInt8 {
      let n = inverted ? -Int(value) : Int(value)
      return UInt8(clamping: (n + 32768) >> 8)
    }
    let x = Int(bit(8)) - Int(bit(4)), y = Int(bit(1)) - Int(bit(2))
    let hats: [UInt8] = [5,4,3,6,8,2,7,0,1]
    var bytes = [UInt8](repeating: 0, count: 64)
    bytes[0] = 1
    bytes[1] = axis(lx); bytes[2] = axis(ly, inverted: true)
    bytes[3] = axis(rx); bytes[4] = axis(ry, inverted: true)
    bytes[5] = hats[(y + 1) * 3 + x + 1] | bit(0x4000)<<4 | bit(0x1000)<<5 | bit(0x2000)<<6 | bit(0x8000)<<7
    bytes[6] = bit(0x100) | bit(0x200)<<1 | (lt > 0 ? 4 : 0) | (rt > 0 ? 8 : 0)
    bytes[6] |= bit(0x20)<<4 | bit(0x10)<<5 | bit(0x40)<<6 | bit(0x80)<<7
    bytes[7] = bit(0x400)
    bytes[8] = lt; bytes[9] = rt
    // DS4 USB status[0]：bit 4 表示已接线，低四位 11 表示充满。
    bytes[30] = 0x1b
    return bytes
  }
}

#if canImport(CoreHID)
@available(macOS 10.15, *)
final class MacOSVirtualGamepad {
  private let device: IOHIDUserDevice

  init?(queue: DispatchQueue, rumble: @escaping (Int, Int) -> Void) {
    let properties: [String: Any] = [
      "VendorID": 0x054c, "ProductID": 0x09cc, "Product": "CloudPlayPlus Gamepad",
      "Transport": "USB", "SerialNumber": UUID().uuidString,
      "ReportDescriptor": MacOSGamepadReport.descriptor,
    ]
    guard let device = IOHIDUserDeviceCreateWithProperties(nil, properties as CFDictionary, 1) else { return nil }
    self.device = device
    IOHIDUserDeviceRegisterSetReportBlock(device) { type, id, data, length in
      guard type == kIOHIDReportTypeOutput, id == 5 else { return kIOReturnUnsupported }
      // IOKit 的编号报告一般包含 ID；也接受去掉 ID 的 31 字节 payload。
      let offset = length == 32 && data[0] == 5 ? 1 : 0
      guard length == 31 + offset else { return kIOReturnBadArgument }
      if data[offset] & 1 != 0 { rumble(Int(data[offset+4])*257, Int(data[offset+3])*257) }
      return kIOReturnSuccess
    }
    IOHIDUserDeviceSetDispatchQueue(device, queue)
    IOHIDUserDeviceActivate(device)
    guard send(MacOSGamepadReport.encode("0 0 0 0 0 0 0")!) else { return nil }
  }

  func send(_ report: [UInt8]) -> Bool {
    report.withUnsafeBufferPointer {
      IOHIDUserDeviceHandleReportWithTimeStamp(device, mach_absolute_time(), $0.baseAddress!, $0.count) == kIOReturnSuccess
    }
  }

  deinit { IOHIDUserDeviceCancel(device) }
}
#endif
