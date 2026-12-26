import Foundation

@main
struct GamepadTests {
  static func main() {
    let neutral = MacOSGamepadReport.encode("0 0 0 0 0 0 0")!
    precondition(Array(neutral.prefix(10)) == [1,128,128,128,128,8,0,0,0,0])
    let report = MacOSGamepadReport.encode("65529 127 255 -32768 32767 32767 -32768")!
    precondition(Array(report.prefix(10)) == [1,0,0,255,255,241,255,1,127,255])
    precondition(report == MacOSGamepadReport.encode(buttons: 65529, lt: 127, rt: 255,
      lx: -32768, ly: 32767, rx: 32767, ry: -32768))
    precondition(report.count == 64)
    // DS4 USB 状态字节：首次中立报告和后续输入都应标为有线满电。
    precondition(neutral[30] == 0x1b && report[30] == 0x1b)
    // 面键按物理位置映射到叉/圈/方块/三角，防止只测全按下而漏掉键位互换。
    for (button, face) in [(0x1000, 0x20), (0x2000, 0x40), (0x4000, 0x10), (0x8000, 0x80)] {
      let bytes = MacOSGamepadReport.encode("\(button) 0 0 0 0 0 0")!
      precondition(Int(bytes[5]) == (8 | face))
    }
    for (buttons, hat) in [(1,0), (9,1), (8,2), (10,3), (2,4), (6,5), (4,6), (5,7), (15,8)] {
      precondition(Int(MacOSGamepadReport.encode("\(buttons) 0 0 0 0 0 0")![5]) == hat)
    }
    for bad in ["0 0", "bad 0 0 0 0 0 0", "0 -1 0 0 0 0 0", "0 0 0 32768 0 0 0"] {
      precondition(MacOSGamepadReport.encode(bad) == nil)
    }
  }
}
