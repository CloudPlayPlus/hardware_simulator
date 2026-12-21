import AppKit
import Foundation
@testable import hardware_simulator

// 仅mock映射读写；不触碰真实用户HID配置。执行生产恢复路径和跨实例lease保护。
@main struct SafetyHarness {
  static func main() {
    precondition(Thread.isMainThread)
    _ = NSApplication.shared
    let child = CommandLine.arguments.dropFirst().first == "--simulate-exit"
    let lease = child ? CommandLine.arguments[2] :
      NSTemporaryDirectory() + "cpp-safety-\(UUID().uuidString).lock"
    ViewerInputCapture.macOSCapsLockRemapLeaseFilePathForTesting = lease
    defer {
      ViewerInputCapture.resetMacOSGlobeKeyProbeCapsLockRemapForTesting()
      ViewerInputCapture.macOSCapsLockRemapLeaseFilePathForTesting = nil
      try? FileManager.default.removeItem(atPath: lease)
    }
    let src = "HIDKeyboardModifierMappingSrc"
    let dst = "HIDKeyboardModifierMappingDst"
    let caps = ViewerInputCapture.macOSCapsLockHidUsageForTesting
    let f20 = ViewerInputCapture.macOSGlobeRemappedF20HidUsageForTesting
    var mapping: [[String: UInt64]] = []
    var writes = 0
    var writeAllowed = true
    let owner = ViewerInputCapture()
    owner.macOSUserKeyMappingReaderForTesting = { mapping }
    owner.macOSUserKeyMappingWriterForTesting = { value in
      writes += 1
      guard writeAllowed else { return false }
      mapping = value
      return true
    }
    owner.macOSFnUsageTypeReaderForTesting = { 1 }
    if child {
      precondition(owner.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
      precondition(mapping == [[src: caps, dst: f20]])
      // Skip deinit and defer, leaving the journal but no live lock owner.
      _exit(0)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = ["--simulate-exit", lease]
    try! process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0)
    UserDefaults.standard.synchronize()
    precondition(ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting)
    mapping = [[src: caps, dst: f20]]
    owner.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()
    precondition(mapping.isEmpty && writes == 1)
    precondition(!ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting)

    precondition(owner.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    let afterArm = writes
    owner.checkInputSourceSafetyForTesting(eligible: true)
    precondition(writes == afterArm && mapping == [[src: caps, dst: f20]])
    let other = ViewerInputCapture()
    other.macOSUserKeyMappingReaderForTesting = { mapping }
    other.macOSUserKeyMappingWriterForTesting = { _ in preconditionFailure("Other live owner overwritten") }
    other.checkInputSourceSafetyForTesting(eligible: false)
    precondition(mapping == [[src: caps, dst: f20]])
    owner.checkInputSourceSafetyForTesting(eligible: false)
    precondition(mapping.isEmpty)
    let restoredWrites = writes
    owner.checkInputSourceSafetyForTesting(eligible: false)
    precondition(writes == restoredWrites)
    precondition(owner.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    owner.inputSourceTapDisabledForTesting()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    precondition(mapping.isEmpty && !owner.ownsMacOSGlobeKeyProbeCapsLockRemapForTesting)
    let afterDisabledWrites = writes
    // 客户自己的Caps→F20没有我们的journal，不应自动清理。
    mapping = [[src: caps, dst: f20]]
    owner.checkInputSourceSafetyForTesting(eligible: false)
    precondition(writes == afterDisabledWrites && !mapping.isEmpty)
    mapping = []
    precondition(owner.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    mapping.append([src: 0x700000004, dst: 0x700000005])
    let userMapping = mapping
    owner.checkInputSourceSafetyForTesting(eligible: false)
    precondition(mapping == userMapping) // 当前用户更新优先。
    ViewerInputCapture.resetMacOSGlobeKeyProbeCapsLockRemapForTesting()
    mapping = []
    precondition(owner.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    writeAllowed = false
    owner.checkInputSourceSafetyForTesting(eligible: false)
    precondition(ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting)
    precondition(!mapping.isEmpty)
    writeAllowed = true
    precondition(owner.stopMacOSGlobeKeyProbeForTesting())
    precondition(mapping.isEmpty)
    // 实际startup路径：Caps冲突不阻断纯tap能力，Caps-only不要求HID tap。
    mapping = [[src: caps, dst: 0x700000029]]
    var hidInstalls = 0
    precondition(owner.startInputCaptureForTesting(caps: true, fn: true, control: true,
      hid: { hidInstalls += 1; return true }, globe: { true }))
    precondition(hidInstalls == 1 && mapping == [[src: caps, dst: 0x700000029]])
    precondition(owner.stopMacOSGlobeKeyProbeForTesting())
    mapping = []
    precondition(owner.startInputCaptureForTesting(caps: true, fn: false, control: false,
      hid: { preconditionFailure("Caps-only must not install HID tap") }, globe: { false }))
    precondition(owner.stopMacOSGlobeKeyProbeForTesting())
    precondition(mapping.isEmpty)
    precondition(!owner.startInputCaptureForTesting(caps: false, fn: true, control: false,
      hid: { true }, globe: { false }))
    precondition(owner.startInputCaptureForTesting(caps: true, fn: true, control: true,
      hid: { false }, globe: { preconditionFailure("Failed HID path must not install Globe") }))
    precondition(mapping == [[src: caps, dst: f20]])
    precondition(owner.stopMacOSGlobeKeyProbeForTesting())
    precondition(mapping.isEmpty)
    precondition(!owner.startInputCaptureForTesting(caps: false, fn: true, control: true,
      hid: { false }, globe: { false }))
    // 两类捕获共享真实registry，输入源停止不能删除系统快捷键的配对up。
    let registry = owner.inputCaptureRegistryForTesting
    let router = MacOSSystemShortcutRouter()
    router.armed = true
    var sent: [Bool] = []
    registry.registerForTesting(id: "system-shortcuts") { type, event in
      let down = type == .keyDown
      let decision = router.handle(code: 48, down: down, flags: event.flags, repeatKey: false)
      if decision == .send { sent.append(down) }
      return decision != .pass
    }
    for id in ["input-source", "globe-system"] {
      registry.registerForTesting(id: id) { _, _ in true }
    }
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true)!
    event.flags = .maskCommand
    precondition(registry.dispatchForTesting(id: "system-shortcuts", type: .keyDown, event: event))
    precondition(owner.stopMacOSGlobeKeyProbeForTesting())
    for id in ["input-source", "globe-system"] {
      precondition(!registry.dispatchForTesting(id: id, type: .keyUp, event: event))
    }
    precondition(registry.dispatchForTesting(id: "system-shortcuts", type: .keyUp, event: event))
    precondition(sent == [true, false] && !router.hasPendingKeys)
    print("PASS: eligible preserved; stale owner restored; other owner/custom mapping protected; idempotent; failure retained journal; retry restored")
  }
}
