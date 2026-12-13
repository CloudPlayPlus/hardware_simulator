import Foundation

@main
enum VirtualDisplayGuardTest {
  static func main() throws {
    var first = MacDisplayBurstGuard()
    var second = MacDisplayBurstGuard()
    for i in 0..<4 {
      precondition(first.admit(at: Double(i)))
    }
    precondition(!first.admit(at: 4))
    precondition(!first.admit(at: 8.99))
    precondition(second.admit(at: 4))
    precondition(first.admit(at: 9))
    // 静默够久，未进入冷却也应清零。
    for i in 0..<4 {
      precondition(first.admit(at: 14 + Double(i)))
    }

    // 仅使用替身进程，绝不连接 WindowServer。
    for script in ["cat >/dev/null", "trap '' TERM; exec /bin/sleep 15"] {
      let child = Process()
      let input = Pipe(), output = Pipe()
      child.executableURL = URL(fileURLWithPath: "/bin/sh")
      child.arguments = ["-c", script]
      child.standardInput = input
      child.standardOutput = output
      try child.run()
      Thread.sleep(forTimeInterval: 0.05)
      stopMacDisplayHelper(child, input: input, output: output)
      precondition(!child.isRunning)
    }
  }
}
