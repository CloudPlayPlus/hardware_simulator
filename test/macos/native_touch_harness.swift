import Foundation
import CoreGraphics
import ColorSync

@main
struct NativeTouchTests {
  static func main() {
    // 不创建触屏也能验证设备绑定所用的 UUID 来自所选显示器。
    let display = CGMainDisplayID()
    if display != kCGNullDirectDisplay && CGDisplayIsOnline(display) != 0 {
      guard let uuid = MacOSNativeTouch.displayUUID(for: display) else {
        preconditionFailure("在线显示器缺少触屏绑定 UUID")
      }
      precondition(CGDisplayGetDisplayIDFromUUID(uuid) == display)
    }
    if #available(macOS 27.0, *) {
      // 不在测试中创建设备或请求权限；27 的接收效果另做真机验收。
    } else {
      precondition(MacOSNativeTouch.create(display: CGMainDisplayID()) == nil)
    }
    var contacts = MacOSTouchContacts()
    let first = contacts.update(id: 100, x: 0.25, y: 0.5, phase: .down)!
    precondition(first[0] == 7 && first[1] == 1 && first.last == 1)
    let second = contacts.update(id: 200, x: 0.75, y: 0.5, phase: .down)!
    precondition(second[0] == 7 && second[6] == 7 && second[7] == 2 && second.last == 2)
    let move = contacts.update(id: 100, x: 0.5, y: 0.5, phase: .move)!
    precondition(move[2] == 0 && move[3] == 128 && move[7] == 2)
    precondition(contacts.update(id: 300, x: 0.5, y: 0.5, phase: .move) == nil)
    precondition(contacts.update(id: 100, x: .nan, y: 0.5, phase: .move) == nil)
    precondition(contacts.update(id: 100, x: -0.1, y: 0.5, phase: .move) == nil)
    let up = contacts.update(id: 100, x: 0.5, y: 0.5, phase: .up)!
    precondition(up[0] == 4 && up[1] == 1 && up[6] == 7)
    let release = contacts.releaseAll()!
    precondition(release[0] == 0 && release[6] == 4 && release[7] == 2 && release.last == 1)
    precondition(contacts.releaseAll() == nil)
    for id in 0..<10 { precondition(contacts.update(id: id, x: 0, y: 1, phase: .down) != nil) }
    precondition(contacts.update(id: 11, x: 0, y: 1, phase: .down) == nil)
    precondition(contacts.releaseAll()!.last == 10)
    // 不同会话的触点 ID 可以相同，清理不能跨设备影响。
    var other = MacOSTouchContacts()
    precondition(other.update(id: 100, x: 0.1, y: 0.2, phase: .down)!.last == 1)
    precondition(contacts.releaseAll() == nil)
    precondition(other.releaseAll()!.last == 1)
    // 拖出画面或收到无效坐标时，抬起仍必须释放已存在的触点。
    for (x, y) in [(1.01, 0.5), (-0.1, 0.5), (Double.nan, 0.5), (0.5, Double.infinity)] {
      var outside = MacOSTouchContacts()
      let down = outside.update(id: 42, x: 0.25, y: 0.75, phase: .down)!
      let up = outside.update(id: 42, x: x, y: y, phase: .up)
      precondition(up != nil, "画面外抬起不能丢弃")
      precondition(up![0] == 4 && up![1...5] == down[1...5])
      precondition(outside.releaseAll() == nil)
      precondition(outside.update(id: 42, x: 0.5, y: 0.5, phase: .down) != nil)
    }
  }
}
