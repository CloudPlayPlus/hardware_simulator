import Foundation

enum MacOSTouchPhase: String { case down, move, up }

/// 标准 HID 触屏报告。每设备独立映射远端 ID，抬起帧保留 ID 和坐标。
struct MacOSTouchContacts {
  static let capacity = 10
  private struct Contact {
    let id: Int
    var x: UInt16
    var y: UInt16
  }
  private var slots = [Contact?](repeating: nil, count: capacity)

  mutating func update(id: Int, x: Double, y: Double, phase: MacOSTouchPhase) -> [UInt8]? {
    let validPosition = x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y)
    // 抬起不能因坐标越界而丢失；无效位置沿用该触点最后的有效坐标。
    guard validPosition || phase == .up else { return nil }
    let existing = slots.firstIndex { $0?.id == id }
    let index: Int
    switch phase {
    case .down:
      guard existing == nil, let free = slots.firstIndex(where: { $0 == nil }) else { return nil }
      index = free
    case .move, .up:
      guard let existing else { return nil }
      index = existing
    }
    if validPosition {
      slots[index] = Contact(id: id, x: UInt16((x * 65535).rounded()), y: UInt16((y * 65535).rounded()))
    }
    let bytes = report(releasing: phase == .up ? Set([index]) : [])
    if phase == .up { slots[index] = nil }
    return bytes
  }

  mutating func releaseAll() -> [UInt8]? {
    let active = Set(slots.indices.filter { slots[$0] != nil })
    guard !active.isEmpty else { return nil }
    let bytes = report(releasing: active)
    slots = [Contact?](repeating: nil, count: Self.capacity)
    return bytes
  }

  private func report(releasing: Set<Int>) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: Self.capacity * 6 + 1)
    for (i, contact) in slots.enumerated() {
      guard let c = contact else { continue }
      bytes[i * 6] = releasing.contains(i) ? 4 : 7
      bytes[i * 6 + 1] = UInt8(i + 1)
      bytes[i * 6 + 2] = UInt8(truncatingIfNeeded: c.x)
      bytes[i * 6 + 3] = UInt8(c.x >> 8)
      bytes[i * 6 + 4] = UInt8(truncatingIfNeeded: c.y)
      bytes[i * 6 + 5] = UInt8(c.y >> 8)
      bytes[Self.capacity * 6] += 1
    }
    return bytes
  }

  static var descriptor: [UInt8] {
    var bytes: [UInt8] = [0x05,0x0d,0x09,0x04,0xa1,0x01]
    let finger: [UInt8] = [
      0x05,0x0d,0x09,0x22,0xa1,0x02,
      0x09,0x42,0x09,0x32,0x09,0x47,
      0x15,0,0x25,1,0x75,1,0x95,3,0x81,2,
      0x75,5,0x95,1,0x81,3,
      0x09,0x51,0x25,UInt8(capacity),0x75,8,0x95,1,0x81,2,
      0x05,1,0x09,0x30,0x09,0x31,0x15,0,0x27,0xff,0xff,0,0,
      0x75,16,0x95,2,0x81,2,0xc0,
    ]
    for _ in 0..<capacity { bytes += finger }
    bytes += [0x05,0x0d,0x09,0x54,0x15,0,0x25,UInt8(capacity),0x75,8,0x95,1,0x81,2,0xc0]
    return bytes
  }
}
