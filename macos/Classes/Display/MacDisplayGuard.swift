#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
import Foundation

// 只在虚拟屏串行队列访问。按尝试计数，成功或断开都不提前清零。
struct MacDisplayBurstGuard {
  private var lastAttempt: TimeInterval?
  private var attempts = 0
  private var blockedUntil: TimeInterval = 0

  mutating func admit(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    guard now >= blockedUntil else { return false }
    if let lastAttempt, now - lastAttempt >= 5 { attempts = 0 }
    guard attempts < 4 else {
      blockedUntil = now + 5
      return false
    }
    lastAttempt = now
    attempts += 1
    return true
  }
}

// 仅回收本插件持有的子进程，等待退出后才可复用槽位。私有 API 阻塞时
// 主线程可能无法处理 EOF / SIGTERM，不让旧 helper 留在后台。
func stopMacDisplayHelper(_ process: Process, input: Pipe, output: Pipe) {
  output.fileHandleForReading.readabilityHandler = nil
  try? input.fileHandleForWriting.close()
  try? output.fileHandleForReading.close()
  guard process.isRunning else { return }
  process.terminate()
  let deadline = ProcessInfo.processInfo.systemUptime + 0.5
  while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
    Thread.sleep(forTimeInterval: 0.01)
  }
  if process.isRunning {
    _ = Darwin.kill(process.processIdentifier, SIGKILL)
  }
  process.waitUntilExit()
}
#endif
