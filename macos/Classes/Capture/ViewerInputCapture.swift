import Cocoa
import FlutterMacOS
import CoreGraphics
import ApplicationServices
import Carbon.HIToolbox
import Darwin
import IOKit.hid

/// The only input-source data allowed to cross from the main/AppKit lane to
/// the serial remote-keyboard lane. The latter must never read TIS directly:
/// doing so previously caused a main-thread dispatch assertion under load.
private enum MacOSInputSourceClass: String {
  case keyboardLayout
  case inputMethod
  case unknown
}

private let macOSInputSourceChangedCallback: CFNotificationCallback = {
  _, observer, _, _, _ in
  guard let observer else { return }
  let plugin = Unmanaged<ViewerInputCapture>
    .fromOpaque(observer)
    .takeUnretainedValue()
  DispatchQueue.main.async { [weak plugin] in
    plugin?.handleMacOSInputSourceChanged()
  }
}

// Reading the snapshot on the repeat queue must never retain AppKit observers.
final class KeyboardLayoutSnapshot {
  private let lock = NSLock()
  private var layout = false

  var isKeyboardLayout: Bool {
    lock.lock()
    defer { lock.unlock() }
    return layout
  }

  fileprivate func update(_ value: Bool) {
    lock.lock()
    layout = value
    lock.unlock()
  }
}

final class ViewerInputCapture {
  weak var methodChannel: FlutterMethodChannel?
  private weak var registrar: FlutterPluginRegistrar?
  private weak var flutterView: NSView?
  private var trackpadScrollMonitor: Any?
  private var macOSGlobeKeyProbeLocalMonitor: Any?
  private let inputCaptureRegistry = MacOSInputCaptureRegistry()
  private lazy var systemShortcutCapture = MacOSSystemShortcutCapture(
    registry: inputCaptureRegistry, view: flutterView,
    emit: { [weak self] event in self?.methodChannel?.invokeMethod("onMacOSSystemShortcut", arguments:event) },
    log: { [weak self] message in self?.macOSSystemShortcutLog(message) })
  private var globeProcessGate = MacOSGlobeProcessGate()
  private var inputSourceChordRouter = MacOSInputSourceChordRouter()
  private var capturesControlSpace = false
  private var inputSourceCaptureEpoch = 0
  private var macOSGlobeKeyProbeCapsLockIsDown = false
  private var macOSGlobeKeyProbeCapturesCapsLock = false
  private var macOSGlobeKeyProbeCapturesFn = false
  private var macOSGlobeKeyProbeOwnsCapsLockRemap = false
  private var macOSGlobeKeyProbeCapsLockRemapLeaseFileDescriptor: Int32?
  private var macOSGlobeKeyProbeStopRequested = false
  private var macOSGlobeKeyProbeRestoreRetryWorkItem: DispatchWorkItem?
  private var macOSGlobeKeyProbeTerminationObserver: NSObjectProtocol?
  private var inputSourceSafetyObservers: [NSObjectProtocol] = []
  private var macOSGlobeKeyProbeLastLeaseFailureReason: String?
  private var macOSGlobeKeyProbeLastRecoveryFailureReason: String?
  private var macOSInputSourceCaptureLastDiagnostic: String?
  let layoutSnapshot = KeyboardLayoutSnapshot()
  private var macOSInputSourceNotificationRegistered = false

  init() {
    // Injection can start before a MethodChannel call reaches this instance,
    // so source classification belongs to the plugin object's own lifecycle.
    // AppKit/TIS work is restricted to the main thread; registration creates
    // this object there in the desktop host.
    if Thread.isMainThread {
      startMacOSInputSourceTracking()
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.startMacOSInputSourceTracking()
      }
    }
  }

  func register(with registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    recoverMacOSGlobeKeyProbeCapsLockRemapIfNeeded()
    registerMacOSGlobeKeyProbeTerminationObserver()
    installInputSourceSafetyWatch()
  }

#if DEBUG
  private var inputCaptureStartFixture: (caps: Bool, fn: Bool, control: Bool, hid: () -> Bool, globe: () -> Bool)?
  func startInputCaptureForTesting(caps: Bool, fn: Bool, control: Bool,
                                  hid: @escaping () -> Bool, globe: @escaping () -> Bool) -> Bool {
    inputCaptureStartFixture = (caps, fn, control, hid, globe)
    defer { inputCaptureStartFixture = nil }
    return startMacOSGlobeKeyProbe()
  }
  var macOSUserKeyMappingReaderForTesting: (() -> MacOSUserKeyMapping?)?
  var macOSUserKeyMappingWriterForTesting: ((MacOSUserKeyMapping) -> Bool)?
  var macOSCapsLockRemapStateSynchronizerForTesting: (() -> Bool)?
  var macOSFnUsageTypeReaderForTesting: (() -> Int32?)?
  static var macOSCapsLockRemapLeaseFilePathForTesting: String?

  static var macOSCapsLockRemapStateDataForTesting: Data? {
    UserDefaults.standard.data(forKey: macOSCapsLockRemapStateKey)
  }

  static let macOSCapsLockHidUsageForTesting: UInt64 = macOSCapsLockHidUsage
  static let macOSGlobeRemappedF20HidUsageForTesting: UInt64 =
    macOSGlobeRemappedF20HidUsage

  func enableMacOSGlobeKeyProbeCapsLockRemapForTesting(
    captureCapsLock: Bool = true
  ) -> Bool {
    enableMacOSGlobeKeyProbeCapsLockRemap(captureCapsLock: captureCapsLock)
      .applied
  }

  func macOSFnInputSourceSwitchEnabledForTesting() -> Bool {
    macOSFnInputSourceSwitchEnabled()
  }

  @discardableResult
  func restoreMacOSGlobeKeyProbeCapsLockRemapForTesting() -> Bool {
    restoreMacOSGlobeKeyProbeCapsLockRemap()
  }

  @discardableResult
  func stopMacOSGlobeKeyProbeForTesting() -> Bool {
    stopMacOSGlobeKeyProbe()
  }

  var inputCaptureRegistryForTesting: MacOSInputCaptureRegistry {
    inputCaptureRegistry
  }

  func stopMacOSGlobeKeyProbeForTerminationForTesting() {
    stopMacOSGlobeKeyProbeForTermination()
  }

  func checkInputSourceSafetyForTesting(eligible: Bool) {
    checkInputSourceSafety(eligible: eligible)
  }

  func inputSourceTapDisabledForTesting() {
    inputSourceTapDisabled()
  }

  func recoverMacOSGlobeKeyProbeCapsLockRemapForTesting() {
    recoverMacOSGlobeKeyProbeCapsLockRemapIfNeeded()
  }

  func abandonMacOSGlobeKeyProbeCapsLockRemapForTesting() {
    macOSGlobeKeyProbeOwnsCapsLockRemap = false
    releaseMacOSGlobeKeyProbeCapsLockRemapLease()
  }

  var ownsMacOSGlobeKeyProbeCapsLockRemapForTesting: Bool {
    macOSGlobeKeyProbeOwnsCapsLockRemap
  }

  static var hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting: Bool {
    UserDefaults.standard.data(forKey: macOSCapsLockRemapStateKey) != nil
  }

  static func resetMacOSGlobeKeyProbeCapsLockRemapForTesting() {
    macOSCapsLockRemapLeaseLock.lock()
    if let owner = macOSCapsLockRemapLeaseOwner,
       let descriptor = owner.macOSGlobeKeyProbeCapsLockRemapLeaseFileDescriptor {
      _ = flock(descriptor, LOCK_UN)
      _ = close(descriptor)
      owner.macOSGlobeKeyProbeCapsLockRemapLeaseFileDescriptor = nil
    }
    macOSCapsLockRemapLeaseOwner = nil
    macOSCapsLockRemapLeaseLock.unlock()
    UserDefaults.standard.removeObject(forKey: macOSCapsLockRemapStateKey)
    UserDefaults.standard.synchronize()
  }
#endif
  deinit {
    for observer in inputSourceSafetyObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    stopTrackpadScrollCapture()
    // `deinit` must never enqueue work that weakly captures this instance:
    // registering an Objective-C weak reference while the object is already
    // deallocating aborts the process. Do the one synchronous restore attempt
    // and retain the persisted journal for the next startup if IOKit rejects
    // it. The regular stream-close path below remains responsible for retrying
    // while the plugin is alive.
    macOSGlobeKeyProbeRestoreRetryWorkItem?.cancel()
    macOSGlobeKeyProbeRestoreRetryWorkItem = nil
    _ = stopMacOSGlobeKeyProbe(scheduleRetry: false, reportStatus: false)
    // A failed restoration deliberately keeps its journal. Closing the lease
    // here lets a future plugin instance treat it as crash recovery instead of
    // being blocked forever by an object that is going away.
    releaseMacOSGlobeKeyProbeCapsLockRemapLease()
    if let macOSGlobeKeyProbeTerminationObserver {
      NotificationCenter.default.removeObserver(macOSGlobeKeyProbeTerminationObserver)
    }
    stopMacOSInputSourceTracking()
    inputCaptureRegistry.unregisterAll()
  }

  private func startTrackpadScrollCapture() -> Bool {
    if trackpadScrollMonitor != nil {
      return flutterView != nil
    }
    flutterView = registrar?.view ?? registrar?.viewController?.view
    guard flutterView != nil else { return false }
    trackpadScrollMonitor = NSEvent.addLocalMonitorForEvents(
      matching: .scrollWheel
    ) { [weak self] event in
      self?.handleTrackpadScroll(event)
      return event
    }
    return true
  }

  private func stopTrackpadScrollCapture() {
    if let trackpadScrollMonitor {
      NSEvent.removeMonitor(trackpadScrollMonitor)
    }
    self.trackpadScrollMonitor = nil
    if macOSGlobeKeyProbeLocalMonitor == nil {
      flutterView = nil
    }
  }

  /// Starts the viewer-only input-source-key probe.
  ///
  /// macOS exposes configured input-source switching through two independent
  /// physical paths. Caps Lock is remapped to F20 while focused; Globe/Fn
  /// is intercepted by a focus-scoped event tap without changing Fn usage type.
  /// Both paths call the
  /// same semantic callback, but neither path is allowed to make the other a
  /// prerequisite.
  private func startMacOSGlobeKeyProbe() -> Bool {
    // A previous teardown can be retrying the system mapping restoration in
    // the background, but it must never keep this stream's input blocked.
    guard !macOSGlobeKeyProbeStopRequested else {
      reportMacOSGlobeKeyProbeStatus(armed: false)
      return false
    }
    if macOSGlobeKeyProbeLocalMonitor != nil {
      return flutterView != nil
    }
    guard Thread.isMainThread else {
      reportMacOSGlobeKeyProbeStatus(armed: false)
      return false
    }
    flutterView = registrar?.view ?? registrar?.viewController?.view
    var windowReady = NSApp.isActive && flutterView?.window?.isKeyWindow == true
#if DEBUG
    if inputCaptureStartFixture != nil { windowReady = true }
#endif
    guard windowReady else {
      reportMacOSGlobeKeyProbeStatus(armed: false)
      return false
    }

    // Do not intercept ordinary Caps Lock or Globe/Fn. These are the exact
    // live settings shown by macOS Keyboard Settings.
    var captureCapsLock = macOSCapsLockInputSourceSwitchEnabled()
    var captureFnInputSource = macOSFnInputSourceSwitchEnabled()
    var controlSpace = macOSControlSpaceInputSourceEnabled()
#if DEBUG
    if let fixture = inputCaptureStartFixture {
      captureCapsLock = fixture.caps
      captureFnInputSource = fixture.fn
      controlSpace = fixture.control
    }
#endif
    let fnUsageType = currentMacOSFnUsageType()
    let configDiagnostic =
      "capsInputSource=\(captureCapsLock), " +
      "fnInputSource=\(captureFnInputSource), " +
      "fnUsageType=\(fnUsageType.map(String.init) ?? "unknown"), " +
      "mapping=\(macOSUserKeyMappingDiagnostic(currentMacOSUserKeyMapping()))"
    guard captureCapsLock || captureFnInputSource || controlSpace else {
      reportMacOSInputSourceCaptureDiagnostic(
        "Viewer input-source capture unavailable: no_configured_key, " +
          configDiagnostic
      )
      flutterView = nil
      reportMacOSGlobeKeyProbeStatus(armed: false)
      return false
    }

    let capsAttempt = enableMacOSGlobeKeyProbeCapsLockRemap(
      captureCapsLock: captureCapsLock
    )
    if !capsAttempt.applied {
      reportMacOSInputSourceCaptureDiagnostic(
        "Viewer Caps capture unavailable: caps=\(capsAttempt.reason), " +
          configDiagnostic
      )
      captureCapsLock = false
    }

    // Fn / Control 只使用局部 event tap；不再修改全局 Fn usage type。
    let needsEventTap = captureFnInputSource || controlSpace
    if needsEventTap && !installInputSourceEventTap() {
      reportMacOSInputSourceCaptureDiagnostic(
        "Viewer Fn/Control capture unavailable: event_tap_unavailable, " +
          configDiagnostic
      )
      captureFnInputSource = false
      controlSpace = false
    }

    macOSGlobeKeyProbeCapturesCapsLock = captureCapsLock
    macOSGlobeKeyProbeCapturesFn = captureFnInputSource
    capturesControlSpace = controlSpace
    macOSGlobeKeyProbeLocalMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .keyUp, .flagsChanged]
    ) { [weak self] event in
      guard let self else { return event }
      return self.handleMacOSGlobeKeyProbe(event) ? nil : event
    }
    guard macOSGlobeKeyProbeLocalMonitor != nil else {
      _ = stopMacOSGlobeKeyProbe()
      reportMacOSGlobeKeyProbeStatus(armed: false)
      return false
    }
    if captureFnInputSource { installGlobeSystemCapture() }
    guard captureCapsLock || capturesControlSpace || macOSGlobeKeyProbeCapturesFn else {
      _ = stopMacOSGlobeKeyProbe()
      return false
    }
    reportMacOSGlobeKeyProbeStatus(armed: true)
    reportMacOSInputSourceCaptureDiagnostic(
      "Viewer input-source capture armed: caps=\(captureCapsLock), " +
      "fn=\(macOSGlobeKeyProbeCapturesFn), " +
      "capsMapping=\(macOSUserKeyMappingDiagnostic(currentMacOSUserKeyMapping())), " +
      "fnUsageTypeDuringCapture=\(currentMacOSFnUsageType().map(String.init) ?? "unknown")."
    )
    return true
  }

  private func reportMacOSGlobeKeyProbeStatus(armed: Bool) {
    methodChannel?.invokeMethod(
      "onMacOSGlobeKeyProbeStatus",
      arguments: ["armed": armed]
    )
  }

  /// Plugin deallocation is not a lifecycle contract: Flutter/plugin teardown
  /// order is undefined during app termination. Restore synchronously while
  /// the registered plugin is still alive so a normal quit never leaves the
  /// user's Caps Lock mapping behind. A failed IOKit restore keeps its durable
  /// journal for startup recovery; it never queues work from `deinit`.
  private func registerMacOSGlobeKeyProbeTerminationObserver() {
    guard macOSGlobeKeyProbeTerminationObserver == nil else { return }
    macOSGlobeKeyProbeTerminationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.stopMacOSGlobeKeyProbeForTermination()
    }
  }

  private func stopMacOSGlobeKeyProbeForTermination() {
    macOSGlobeKeyProbeRestoreRetryWorkItem?.cancel()
    macOSGlobeKeyProbeRestoreRetryWorkItem = nil
    _ = stopMacOSGlobeKeyProbe(scheduleRetry: false, reportStatus: false)
  }

  private func installInputSourceSafetyWatch() {
    guard inputSourceSafetyObservers.isEmpty else { return }
    for name in [NSApplication.didResignActiveNotification,
                 NSApplication.didBecomeActiveNotification,
                 NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification,
                 NSWindow.willCloseNotification] {
      let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        guard let self else { return }
        if name == NSWindow.didResignKeyNotification || name == NSWindow.willCloseNotification {
          guard let window = notification.object as? NSWindow,
                window === self.flutterView?.window else { return }
        }
        let losingFocus = name == NSApplication.didResignActiveNotification ||
          name == NSWindow.didResignKeyNotification || name == NSWindow.willCloseNotification
        let eligible = !losingFocus && NSApp.isActive && self.flutterView?.window?.isKeyWindow == true &&
          self.macOSGlobeKeyProbeLocalMonitor != nil &&
          (!(self.macOSGlobeKeyProbeCapturesFn || self.capturesControlSpace) ||
            self.inputCaptureRegistry.isActive(id: "input-source"))
        self.checkInputSourceSafety(eligible: eligible)
      }
      inputSourceSafetyObservers.append(observer)
    }
  }

  private func checkInputSourceSafety(eligible: Bool) {
    guard Thread.isMainThread else { return }
    if macOSGlobeKeyProbeStopRequested {
      // 已有100ms恢复重试在处理，不额外重复写映射或刷日志。
      return
    }
    let hasCapture = macOSGlobeKeyProbeLocalMonitor != nil
    if !eligible && (hasCapture || macOSGlobeKeyProbeOwnsCapsLockRemap) {
      macOSInputSourceDiagnosticLog("input_source_safety stop reason=inactive_or_unhealthy ownedCaps=\(macOSGlobeKeyProbeOwnsCapsLockRemap)")
      _ = stopMacOSGlobeKeyProbe()
      return
    }
    // 只处理带本产品journal的遗留状态，并先拿lease，避免另一实例仍在接管。
    if !hasCapture && !macOSGlobeKeyProbeOwnsCapsLockRemap &&
        UserDefaults.standard.data(forKey: Self.macOSCapsLockRemapStateKey) != nil {
      Self.withMacOSCapsLockRemapRecoveryLease { [weak self] in
        guard let self else { return }
        _ = self.recoverMacOSGlobeKeyProbeCapsLockRemapWhileLeaseHeld()
      }
    }
  }

  /// Stops stream-specific capture immediately. Mapping restoration continues
  /// independently when IOHID transiently fails, so closing one stream never
  /// blocks the user's local keyboard or another part of the application.
  @discardableResult
  private func stopMacOSGlobeKeyProbe(
    scheduleRetry: Bool = true,
    reportStatus: Bool = true
  ) -> Bool {
    macOSGlobeKeyProbeStopRequested = true
    if let monitor = macOSGlobeKeyProbeLocalMonitor {
      NSEvent.removeMonitor(monitor)
    }
    macOSGlobeKeyProbeLocalMonitor = nil
    inputCaptureRegistry.unregister(id: "input-source")
    inputCaptureRegistry.unregister(id: "globe-system")
    globeProcessGate.reset()
    inputSourceChordRouter.reset()
    inputSourceCaptureEpoch += 1
    capturesControlSpace = false
    macOSGlobeKeyProbeCapsLockIsDown = false
    macOSGlobeKeyProbeCapturesCapsLock = false
    macOSGlobeKeyProbeCapturesFn = false
    if trackpadScrollMonitor == nil {
      flutterView = nil
    }
    if reportStatus {
      reportMacOSGlobeKeyProbeStatus(armed: false)
    }
    macOSInputSourceCaptureLastDiagnostic = nil
    let restored = restoreMacOSGlobeKeyProbeCapsLockRemap()
    if !restored {
      reportMacOSInputSourceCaptureDiagnostic("Caps input-source mapping restore failed")
    }
    if restored {
      finishMacOSGlobeKeyProbeStopIfRestored()
    } else if scheduleRetry {
      scheduleMacOSGlobeKeyProbeRestoreRetry()
    }
    return restored
  }

  @discardableResult
  private func finishMacOSGlobeKeyProbeStopIfRestored() -> Bool {
    guard macOSGlobeKeyProbeStopRequested else { return true }
    guard restoreMacOSGlobeKeyProbeCapsLockRemap() else {
      scheduleMacOSGlobeKeyProbeRestoreRetry()
      return false
    }
    macOSGlobeKeyProbeStopRequested = false
    macOSGlobeKeyProbeRestoreRetryWorkItem?.cancel()
    macOSGlobeKeyProbeRestoreRetryWorkItem = nil
    releaseMacOSGlobeKeyProbeCapsLockRemapLease()
    return true
  }

  private func scheduleMacOSGlobeKeyProbeRestoreRetry() {
    guard macOSGlobeKeyProbeRestoreRetryWorkItem == nil else { return }
    let retry = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.macOSGlobeKeyProbeRestoreRetryWorkItem = nil
      _ = self.finishMacOSGlobeKeyProbeStopIfRestored()
    }
    macOSGlobeKeyProbeRestoreRetryWorkItem = retry
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: retry)
  }

  // Caps Lock is HID Keyboard/Keypad page 0x07, usage 0x39. Only Caps is
  // mapped to unused F20 (virtual keycode 0x5A). The Globe/Fn Top Case usage
  // must not enter UserKeyMapping: on real hardware that mapping has no
  // reliable readback/apply behaviour, which previously prevented both paths
  // from arming.
  private static let macOSCapsLockHidUsage: UInt64 = 0x700000039
  private static let macOSGlobeRemappedF20HidUsage: UInt64 = 0x70000006F
  private static let macOSGlobeRemappedF20KeyCode: UInt16 = 0x5A
  private static let macOSFnUsageTypeChangeInputSource: Int32 = 1
  private static let macOSUserKeyMappingSourceKey =
    "HIDKeyboardModifierMappingSrc"
  private static let macOSUserKeyMappingDestinationKey =
    "HIDKeyboardModifierMappingDst"
  private static let macOSUserKeyMappingKey = "UserKeyMapping" as CFString
  private static let macOSCapsLockRemapStateVersion = 1
  static var macOSCapsLockRemapStateKey: String {
#if DEBUG
    // Keep each test's simulated journal paired with its own advisory lock.
    if let lease = macOSCapsLockRemapLeaseFilePathForTesting {
      return "test.capsLockRemap." + lease
    }
#endif
    return "com.cloudplayplus.hardwareSimulator.macosCapsLockRemapState"
  }
  private static let macOSCapsLockRemapLeaseLock = NSLock()
  private static weak var macOSCapsLockRemapLeaseOwner: ViewerInputCapture?
  private struct MacOSGlobeKeyProbeRemapAttempt {
    let applied: Bool
    let reason: String

    static func success(_ reason: String) -> Self {
      Self(applied: true, reason: reason)
    }

    static func failure(_ reason: String) -> Self {
      Self(applied: false, reason: reason)
    }
  }

  private typealias MacOSGetFnUsageType = @convention(c) () -> Int32
  private static let macOSFnUsageTypeGetter: MacOSGetFnUsageType? = {
    guard
      let carbon = dlopen(
        "/System/Library/Frameworks/Carbon.framework/Carbon",
        RTLD_LAZY
      ),
      let get = dlsym(carbon, "TISGetFnUsageType")
    else {
      return nil
    }
    return unsafeBitCast(get, to: MacOSGetFnUsageType.self)
  }()

  /// `UserKeyMapping` is a per-user global. Hold this advisory lock for the
  /// full lifetime of our mapping, rather than treating a matching mapping as
  /// a crash remnant. That lets a new process distinguish a live owner from a
  /// crashed one: macOS closes the file descriptor when the owner dies.
  private static func macOSCapsLockRemapLeaseFilePath() -> String? {
#if DEBUG
    if let macOSCapsLockRemapLeaseFilePathForTesting {
      return macOSCapsLockRemapLeaseFilePathForTesting
    }
#endif
    guard let supportDirectory = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first else {
      return nil
    }
    let directory = supportDirectory.appendingPathComponent(
      "CloudPlayPlus",
      isDirectory: true
    )
    do {
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    } catch {
      return nil
    }
    return directory.appendingPathComponent(
      "macos-caps-lock-remap.lock",
      isDirectory: false
    ).path
  }

  private static func withMacOSCapsLockRemapRecoveryLease(
    _ body: () -> Void
  ) {
    macOSCapsLockRemapLeaseLock.lock()
    defer { macOSCapsLockRemapLeaseLock.unlock() }
    guard
      macOSCapsLockRemapLeaseOwner == nil,
      let path = macOSCapsLockRemapLeaseFilePath()
    else {
      return
    }
    let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { return }
    defer { _ = close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return }
    defer { _ = flock(descriptor, LOCK_UN) }
    body()
  }

  private func acquireMacOSGlobeKeyProbeCapsLockRemapLease() -> Bool {
    Self.macOSCapsLockRemapLeaseLock.lock()
    defer { Self.macOSCapsLockRemapLeaseLock.unlock() }
    if Self.macOSCapsLockRemapLeaseOwner === self {
      macOSGlobeKeyProbeLastLeaseFailureReason = nil
      return true
    }
    guard
      Self.macOSCapsLockRemapLeaseOwner == nil,
      let path = Self.macOSCapsLockRemapLeaseFilePath()
    else {
      macOSGlobeKeyProbeLastLeaseFailureReason =
        Self.macOSCapsLockRemapLeaseOwner == nil
        ? "lease_path_unavailable"
        : "lease_owned_by_another_plugin_instance"
      return false
    }
    let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else {
      macOSGlobeKeyProbeLastLeaseFailureReason = "lease_open_failed_errno=\(errno)"
      return false
    }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      macOSGlobeKeyProbeLastLeaseFailureReason = "lease_busy_errno=\(errno)"
      _ = close(descriptor)
      return false
    }
    macOSGlobeKeyProbeCapsLockRemapLeaseFileDescriptor = descriptor
    Self.macOSCapsLockRemapLeaseOwner = self
    macOSGlobeKeyProbeLastLeaseFailureReason = nil
    return true
  }

  private func releaseMacOSGlobeKeyProbeCapsLockRemapLease() {
    Self.macOSCapsLockRemapLeaseLock.lock()
    defer { Self.macOSCapsLockRemapLeaseLock.unlock() }
    // Weak references are already nil during deinit. The instance still
    // owns its descriptor and must close it even after a failed restore.
    if let descriptor = macOSGlobeKeyProbeCapsLockRemapLeaseFileDescriptor {
      _ = flock(descriptor, LOCK_UN)
      _ = close(descriptor)
    }
    macOSGlobeKeyProbeCapsLockRemapLeaseFileDescriptor = nil
    if Self.macOSCapsLockRemapLeaseOwner === self {
      Self.macOSCapsLockRemapLeaseOwner = nil
    }
  }

  private func handleMacOSGlobeKeyProbe(_ event: NSEvent) -> Bool {
    guard
      let flutterView,
      let flutterWindow = flutterView.window,
      NSApp.isActive,
      NSApp.keyWindow === flutterWindow
    else {
      return false
    }

    if macOSGlobeKeyProbeCapturesCapsLock,
       event.keyCode == Self.macOSGlobeRemappedF20KeyCode {
      let isDown = event.type == .keyDown
      if isDown && !macOSGlobeKeyProbeCapsLockIsDown {
        emitMacOSInputSourceKeyCapture()
      }
      macOSGlobeKeyProbeCapsLockIsDown = isDown
      return true
    }

    return false
  }

  private func macOSControlSpaceInputSourceEnabled() -> Bool {
    // 只读当前系统输入源快捷键，不创建/改写符号快捷键。
    guard let preferences = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString,
        "com.apple.symbolichotkeys" as CFString) as? [String: Any] else { return false }
    return ["60", "61"].contains { id in
      guard let entry = preferences[id] as? [String: Any], entry["enabled"] as? Bool == true,
            let value = entry["value"] as? [String: Any],
            let parameters = value["parameters"] as? [NSNumber], parameters.count == 3 else { return false }
      return parameters[1].intValue == 49 && parameters[2].uint64Value == CGEventFlags.maskControl.rawValue
    }
  }

  private func installInputSourceEventTap() -> Bool {
#if DEBUG
    if let fixture = inputCaptureStartFixture { return fixture.hid() }
#endif
    let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    return inputCaptureRegistry.register(id: "input-source", mask: mask) { [weak self] type, event in
      guard let self else { return false }
      if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        self.inputSourceTapDisabled()
        return false
      }
      guard self.hasFocusedInputSourceCapture else {
        self.inputSourceChordRouter.reset()
        self.globeProcessGate.reset()
        return false
      }
      _ = self.globeProcessGate.cancelForNewAction(type: type, flags: event.flags)
      let decision = self.inputSourceChordRouter.handle(type: type,
        code: Int(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags,
        captureFn: self.macOSGlobeKeyProbeCapturesFn, captureControlSpace: self.capturesControlSpace)
      if let kind = decision.intent {
        if kind == "fn" { self.globeProcessGate.completedFn(now: ProcessInfo.processInfo.systemUptime) }
        self.emitMacOSInputSourceKeyCapture()
      }
      return decision.consume
    }
  }

  private var hasFocusedInputSourceCapture: Bool {
    NSApp.isActive && flutterView?.window?.isKeyWindow == true && macOSGlobeKeyProbeLocalMonitor != nil
  }

  private func installGlobeSystemCapture() {
#if DEBUG
    if let fixture = inputCaptureStartFixture {
      macOSGlobeKeyProbeCapturesFn = fixture.globe()
      return
    }
#endif
    guard let target = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextInputSwitcher").first,
          target.executableURL?.path == "/System/Library/CoreServices/TextInputSwitcher.app/Contents/MacOS/TextInputSwitcher" else {
      macOSInputSourceDiagnosticLog("Globe capture unavailable: TextInputSwitcher is not running")
      macOSGlobeKeyProbeCapturesFn = false
      return
    }
    let installed = inputCaptureRegistry.register(id: "globe-system", processID: target.processIdentifier,
      mask: CGEventMask(1) << 14) { [weak self] type, event in
      guard let self else { return false }
      if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        self.inputSourceTapDisabled()
        return false
      }
      guard self.hasFocusedInputSourceCapture, self.macOSGlobeKeyProbeCapturesFn else {
        self.globeProcessGate.reset()
        return false
      }
      guard let native = NSEvent(cgEvent: event), native.type == .systemDefined else { return false }
      return self.globeProcessGate.consume(type: type.rawValue, subtype: Int(native.subtype.rawValue),
        data1: native.data1, now: ProcessInfo.processInfo.systemUptime)
    }
    if !installed { macOSGlobeKeyProbeCapturesFn = false }
    if !installed { reportMacOSInputSourceCaptureDiagnostic("Globe system capture unavailable") }
  }

  private func inputSourceTapDisabled() {
    inputSourceChordRouter.reset()
    globeProcessGate.reset()
    macOSGlobeKeyProbeCapturesFn = false
    // 回调返回后统一注销，通知Dart失效并恢复映射；由既有受focus约束重试重建。
    DispatchQueue.main.async { [weak self] in _ = self?.stopMacOSGlobeKeyProbe() }
  }

  private func emitMacOSInputSourceKeyCapture() {
    let epoch = inputSourceCaptureEpoch
    DispatchQueue.main.async { [weak self] in
      guard let self, self.inputSourceCaptureEpoch == epoch,
            self.hasFocusedInputSourceCapture else { return }
      self.methodChannel?.invokeMethod("onMacOSGlobeKeyProbe", arguments: [:])
    }
  }

  typealias MacOSUserKeyMapping = [[String: UInt64]]
  private typealias MacOSIsRomanSwitchEnabled = @convention(c) () -> Bool

  private struct MacOSCapsLockRemapState: Codable {
    let version: Int
    let originalMapping: MacOSUserKeyMapping
    let expectedMapping: MacOSUserKeyMapping
  }

  /// Reads the same live state used by Keyboard Settings for the Caps-Lock
  /// input-source-switch toggle. This is intentionally not derived from the
  /// input method's capability declaration: a capable IME can remain enabled
  /// while the user has turned the feature off.
  private func macOSCapsLockInputSourceSwitchEnabled() -> Bool {
    guard
      let carbon = dlopen(
        "/System/Library/Frameworks/Carbon.framework/Carbon",
        RTLD_LAZY
      ),
      let symbol = dlsym(
        carbon,
        "TISIsRomanSwitchEnabled"
      )
    else {
      return false
    }
    let isEnabled = unsafeBitCast(
      symbol,
      to: MacOSIsRomanSwitchEnabled.self
    )
    return isEnabled()
  }

  /// Reads the live Keyboard Settings choice for "Press 🌐 key to". The
  /// runtime symbol is intentionally resolved dynamically because Carbon does
  /// not expose this as a stable public Swift API. Fail closed on an absent or
  /// unknown value so ordinary Globe/Fn actions remain local.
  private func macOSFnInputSourceSwitchEnabled() -> Bool {
    currentMacOSFnUsageType() == Self.macOSFnUsageTypeChangeInputSource
  }

  private func currentMacOSFnUsageType() -> Int32? {
#if DEBUG
    if let macOSFnUsageTypeReaderForTesting {
      return macOSFnUsageTypeReaderForTesting()
    }
#endif
    return Self.macOSFnUsageTypeGetter?()
  }

  /// Restores a remap left only by a previous CloudPlayPlus crash. The
  /// recovery lease prevents a second engine/process from restoring a mapping
  /// that an existing viewer still owns.
  private func recoverMacOSGlobeKeyProbeCapsLockRemapIfNeeded() {
    Self.withMacOSCapsLockRemapRecoveryLease { [weak self] in
      guard let self else { return }
      let recovered = self.recoverMacOSGlobeKeyProbeCapsLockRemapWhileLeaseHeld()
      self.macOSInputSourceDiagnosticLog(
        "Startup input-source mapping recovery result=\(recovered), " +
          "reason=\(self.macOSGlobeKeyProbeLastRecoveryFailureReason ?? "none"), " +
          "mapping=\(self.macOSUserKeyMappingDiagnostic(self.currentMacOSUserKeyMapping()))"
      )
    }
  }

  /// The caller must hold either the temporary recovery lease or this
  /// instance's active owner lease.
  @discardableResult
  private func recoverMacOSGlobeKeyProbeCapsLockRemapWhileLeaseHeld() -> Bool {
    macOSGlobeKeyProbeLastRecoveryFailureReason = nil
    guard
      let data = UserDefaults.standard.data(
        forKey: Self.macOSCapsLockRemapStateKey
      )
    else {
      return true
    }
    guard let currentMapping = currentMacOSUserKeyMapping() else {
      macOSGlobeKeyProbeLastRecoveryFailureReason = "recovery_mapping_unreadable"
      return false
    }
    guard
      let state = try? JSONDecoder().decode(
        MacOSCapsLockRemapState.self,
        from: data
      ),
      state.version == Self.macOSCapsLockRemapStateVersion
    else {
      // A previous experimental build wrote a journal format that this
      // version cannot decode. Do not use it to mutate a nonempty user-wide
      // mapping. If the live mapping is already empty, though, there is no
      // product remap left to restore and retaining a corrupt journal would
      // permanently disable the user's configured input-source keys.
      guard currentMapping.isEmpty else {
        macOSGlobeKeyProbeLastRecoveryFailureReason =
          "recovery_journal_unreadable_live_mapping_not_empty"
        return false
      }
      clearMacOSGlobeKeyProbeCapsLockRemapState()
      macOSInputSourceDiagnosticLog(
        "Discarded unreadable legacy Caps recovery journal after confirming " +
          "an empty live UserKeyMapping."
      )
      return true
    }
    if macOSUserKeyMappingsEqual(currentMapping, state.originalMapping) ||
        !macOSUserKeyMappingsEqual(currentMapping, state.expectedMapping) {
      // It was already restored, or the user changed this mapping after our
      // process exited. The current user state wins in both cases. An
      // externally modified mapping is not confirmation that the original
      // mapping was restored, so retain the journal rather than losing the
      // only recovery record after a failed/contended IOHID transition.
      if macOSUserKeyMappingsEqual(currentMapping, state.originalMapping) {
        clearMacOSGlobeKeyProbeCapsLockRemapState()
      }
      return true
    }

    guard
      setMacOSUserKeyMapping(state.originalMapping),
      macOSUserKeyMappingsEqual(
        currentMacOSUserKeyMapping(),
        state.originalMapping
      )
    else {
      // Keep the journal. A later startup can safely retry a transient IOHID
      // failure, because the lease proves no live owner is being interrupted.
      macOSGlobeKeyProbeLastRecoveryFailureReason = "recovery_write_or_readback_failed"
      return false
    }
    clearMacOSGlobeKeyProbeCapsLockRemapState()
    return true
  }

  private func enableMacOSGlobeKeyProbeCapsLockRemap(
    captureCapsLock: Bool
  ) -> MacOSGlobeKeyProbeRemapAttempt {
    guard captureCapsLock else {
      // Fn使用event tap，不依赖全局UserKeyMapping事务。
      return .success("not_configured")
    }
    guard acquireMacOSGlobeKeyProbeCapsLockRemapLease() else {
      return .failure(
        macOSGlobeKeyProbeLastLeaseFailureReason ?? "lease_acquisition_failed"
      )
    }
    guard recoverMacOSGlobeKeyProbeCapsLockRemapWhileLeaseHeld() else {
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure(
        macOSGlobeKeyProbeLastRecoveryFailureReason ?? "recovery_failed"
      )
    }
    // A failed read must never be treated as an empty user mapping: doing so
    // could overwrite a mapping that we failed to observe.
    guard let originalMapping = currentMacOSUserKeyMapping() else {
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure("mapping_unreadable_before_apply")
    }
    // The monitor consumes every F20 event while armed. A user mapping from
    // any other physical key to F20 would therefore be swallowed even though
    // that key was not configured as an input-source switch. Refuse to arm
    // instead of broadening local key capture.
    let hasUnrelatedF20Mapping = originalMapping.contains { mapping in
      mapping[Self.macOSUserKeyMappingDestinationKey] ==
        Self.macOSGlobeRemappedF20HidUsage &&
        mapping[Self.macOSUserKeyMappingSourceKey] != Self.macOSCapsLockHidUsage
    }
    guard !hasUnrelatedF20Mapping else {
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure(
        "unrelated_f20_mapping_conflict " +
          macOSUserKeyMappingDiagnostic(originalMapping)
      )
    }
    var expectedMapping = originalMapping
    var addedRemap = false

    func appendRequiredRemap(_ sourceUsage: UInt64) -> String? {
      let mappings = originalMapping.filter {
        $0[Self.macOSUserKeyMappingSourceKey] == sourceUsage
      }
      guard mappings.count <= 1 else {
        return "multiple_source_mappings source=\(macOSHidUsageDiagnostic(sourceUsage))"
      }
      if let existingMapping = mappings.first {
        // A user-owned mapping always wins. Reuse only the exact F20 mapping
        // this capture needs, without claiming ownership of it.
        guard existingMapping[Self.macOSUserKeyMappingDestinationKey] ==
          Self.macOSGlobeRemappedF20HidUsage
        else {
          return "source_mapping_conflict source=\(macOSHidUsageDiagnostic(sourceUsage))"
        }
        return nil
      }
      expectedMapping.append([
        Self.macOSUserKeyMappingSourceKey: sourceUsage,
        Self.macOSUserKeyMappingDestinationKey: Self.macOSGlobeRemappedF20HidUsage,
      ])
      addedRemap = true
      return nil
    }

    let remapFailure = appendRequiredRemap(Self.macOSCapsLockHidUsage)
    if let remapFailure {
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure(remapFailure)
    }

    // 用户已自行映射Caps→F20时只复用，不认领或恢复该映射。
    guard addedRemap else {
      return .success("reused_exact_existing_f20_mapping")
    }
    let state = MacOSCapsLockRemapState(
      version: Self.macOSCapsLockRemapStateVersion,
      originalMapping: originalMapping,
      expectedMapping: expectedMapping
    )
    guard
      let data = try? JSONEncoder().encode(state)
    else {
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure("journal_encode_failed")
    }
    // Persist the recovery record before altering the system-wide mapping. A
    // cached preference is not enough: if the process dies before it reaches
    // disk, recovery could lose the original Caps Lock mapping forever.
    guard persistMacOSGlobeKeyProbeCapsLockRemapState(data) else {
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure("journal_persist_or_readback_failed")
    }
    let mappingApplied = setMacOSUserKeyMapping(expectedMapping)
    let readback = currentMacOSUserKeyMapping()
    guard
      mappingApplied,
      macOSUserKeyMappingsEqual(readback, expectedMapping)
    else {
      var rollback = "not_attempted"
      if
        mappingApplied,
        macOSUserKeyMappingIsSubset(readback, of: expectedMapping)
      {
        _ = setMacOSUserKeyMapping(originalMapping)
        rollback = macOSUserKeyMappingsEqual(
          currentMacOSUserKeyMapping(),
          originalMapping
        )
          ? "restored_original"
          : "write_or_readback_failed"
      }
      if macOSUserKeyMappingsEqual(
        currentMacOSUserKeyMapping(),
        originalMapping
      ) {
        clearMacOSGlobeKeyProbeCapsLockRemapState()
      }
      releaseMacOSGlobeKeyProbeCapsLockRemapLease()
      return .failure(
        "mapping_apply_or_readback_failed set=\(mappingApplied), " +
          "expected=\(macOSUserKeyMappingDiagnostic(expectedMapping)), " +
          "readback=\(macOSUserKeyMappingDiagnostic(readback)), " +
          "rollback=\(rollback)"
      )
    }
    macOSGlobeKeyProbeOwnsCapsLockRemap = true
    return .success(
      "applied " + macOSUserKeyMappingDiagnostic(expectedMapping)
    )
  }

  @discardableResult
  private func restoreMacOSGlobeKeyProbeCapsLockRemap() -> Bool {
    macOSGlobeKeyProbeLastRecoveryFailureReason = nil
    guard macOSGlobeKeyProbeOwnsCapsLockRemap else { return true }
    guard
      let data = UserDefaults.standard.data(
        forKey: Self.macOSCapsLockRemapStateKey
      ),
      let state = try? JSONDecoder().decode(
        MacOSCapsLockRemapState.self,
        from: data
      ),
      state.version == Self.macOSCapsLockRemapStateVersion
    else {
      macOSGlobeKeyProbeLastRecoveryFailureReason = "restore_journal_unreadable"
      return false
    }
    guard let currentMapping = currentMacOSUserKeyMapping() else {
      macOSGlobeKeyProbeLastRecoveryFailureReason = "restore_mapping_unreadable"
      return false
    }
    if macOSUserKeyMappingsEqual(currentMapping, state.originalMapping) ||
        !macOSUserKeyMappingsEqual(currentMapping, state.expectedMapping) {
      if macOSUserKeyMappingsEqual(currentMapping, state.originalMapping) {
        clearMacOSGlobeKeyProbeCapsLockRemapState()
      }
      macOSGlobeKeyProbeOwnsCapsLockRemap = false
      return true
    }
    guard
      setMacOSUserKeyMapping(state.originalMapping),
      macOSUserKeyMappingsEqual(
        currentMacOSUserKeyMapping(),
        state.originalMapping
      )
    else {
      // Do not discard the only recovery record when the IOHID write or its
      // confirmation fails. The next owner can retry after this lease closes.
      macOSGlobeKeyProbeLastRecoveryFailureReason =
        "restore_write_or_readback_failed"
      return false
    }
    clearMacOSGlobeKeyProbeCapsLockRemapState()
    macOSGlobeKeyProbeOwnsCapsLockRemap = false
    return true
  }

  private func clearMacOSGlobeKeyProbeCapsLockRemapState() {
    UserDefaults.standard.removeObject(forKey: Self.macOSCapsLockRemapStateKey)
    UserDefaults.standard.synchronize()
  }

  /// Synchronously commits the recovery journal before mutating the global
  /// event-system mapping. The matching read verifies the exact bytes are
  /// available through the persistent preference boundary.
  private func persistMacOSGlobeKeyProbeCapsLockRemapState(_ data: Data) -> Bool {
    UserDefaults.standard.set(data, forKey: Self.macOSCapsLockRemapStateKey)
    guard
      synchronizeMacOSGlobeKeyProbeCapsLockRemapState(),
      UserDefaults.standard.data(forKey: Self.macOSCapsLockRemapStateKey) == data
    else {
      UserDefaults.standard.removeObject(forKey: Self.macOSCapsLockRemapStateKey)
      _ = UserDefaults.standard.synchronize()
      return false
    }
    return true
  }

  private func synchronizeMacOSGlobeKeyProbeCapsLockRemapState() -> Bool {
#if DEBUG
    if let macOSCapsLockRemapStateSynchronizerForTesting {
      return macOSCapsLockRemapStateSynchronizerForTesting()
    }
#endif
    return UserDefaults.standard.synchronize()
  }

  private func currentMacOSUserKeyMapping() -> MacOSUserKeyMapping? {
#if DEBUG
    if let macOSUserKeyMappingReaderForTesting {
      return macOSUserKeyMappingReaderForTesting()
    }
#endif
    let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    guard let rawMapping = IOHIDEventSystemClientCopyProperty(
      client,
      Self.macOSUserKeyMappingKey
    ) else {
      // IOHID omits UserKeyMapping when the user has no custom mappings. That
      // is the canonical empty mapping, not a failed read.
      return []
    }
    // IOHID bridges this property differently across macOS releases and
    // keyboard drivers (`NSArray` / `NSDictionary` vs a typed Swift array).
    // Normalize the Objective-C containers explicitly; treating a valid custom
    // mapping as unreadable leaves the controller key path permanently off.
    guard let mappings = rawMapping as? NSArray else { return nil }
    var normalizedMappings: MacOSUserKeyMapping = []
    for rawItem in mappings {
      guard let rawItem = rawItem as? NSDictionary else { return nil }
      var mapping: [String: UInt64] = [:]
      for (rawKey, rawValue) in rawItem {
        guard
          let key = rawKey as? String,
          let value = rawValue as? NSNumber
        else {
          return nil
        }
        mapping[key] = value.uint64Value
      }
      normalizedMappings.append(mapping)
    }
    return normalizedMappings
  }

  private func setMacOSUserKeyMapping(_ mapping: MacOSUserKeyMapping) -> Bool {
#if DEBUG
    if let macOSUserKeyMappingWriterForTesting {
      return macOSUserKeyMappingWriterForTesting(mapping)
    }
#endif
    let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    let bridgedMapping = mapping.map { item in
      Dictionary(
        uniqueKeysWithValues: item.map { key, value in
          (key, NSNumber(value: value))
        }
      ) as NSDictionary
    } as NSArray
    return IOHIDEventSystemClientSetProperty(
      client,
      Self.macOSUserKeyMappingKey,
      bridgedMapping
    )
  }

  private func macOSSelectableKeyboardInputSources() -> [TISInputSource] {
    let filter = [
      kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource,
    ] as CFDictionary
    let sourceList = TISCreateInputSourceList(filter, false)
      .takeRetainedValue() as NSArray
    return sourceList.map { $0 as! TISInputSource }.filter { source in
      guard
        let enabledValue = TISGetInputSourceProperty(
          source,
          kTISPropertyInputSourceIsEnabled
        ),
        let selectableValue = TISGetInputSourceProperty(
          source,
          kTISPropertyInputSourceIsSelectCapable
        )
      else {
        return false
      }
      let enabled = Unmanaged<CFBoolean>
        .fromOpaque(enabledValue)
        .takeUnretainedValue()
      let selectable = Unmanaged<CFBoolean>
        .fromOpaque(selectableValue)
        .takeUnretainedValue()
      return CFBooleanGetValue(enabled) && CFBooleanGetValue(selectable)
    }
  }

  private func macOSInputSourceClass(_ source: TISInputSource) -> MacOSInputSourceClass {
    guard let rawType = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
    else {
      return .unknown
    }
    let type = Unmanaged<CFString>.fromOpaque(rawType).takeUnretainedValue()
    if CFEqual(type, kTISTypeKeyboardLayout) {
      return .keyboardLayout
    }
    return .inputMethod
  }

  private func refreshMacOSInputSourceSnapshot() {
    guard Thread.isMainThread else { return }
    let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    let sourceClass = macOSInputSourceClass(current)
    layoutSnapshot.update(sourceClass == .keyboardLayout)
  }

  private func startMacOSInputSourceTracking() {
    guard Thread.isMainThread else { return }
    refreshMacOSInputSourceSnapshot()
    guard !macOSInputSourceNotificationRegistered else { return }
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDistributedCenter(),
      Unmanaged.passUnretained(self).toOpaque(),
      macOSInputSourceChangedCallback,
      kTISNotifySelectedKeyboardInputSourceChanged,
      nil,
      .deliverImmediately
    )
    macOSInputSourceNotificationRegistered = true
  }

  private func stopMacOSInputSourceTracking() {
    guard macOSInputSourceNotificationRegistered else { return }
    CFNotificationCenterRemoveObserver(
      CFNotificationCenterGetDistributedCenter(),
      Unmanaged.passUnretained(self).toOpaque(),
      CFNotificationName(kTISNotifySelectedKeyboardInputSourceChanged!),
      nil
    )
    macOSInputSourceNotificationRegistered = false
  }

  fileprivate func handleMacOSInputSourceChanged() {
    guard Thread.isMainThread else { return }
    refreshMacOSInputSourceSnapshot()
  }

  /// Selects the next enabled/selectable keyboard input source owned by this
  /// macOS Host.
  ///
  /// The Viewer supplies no source identity or language. The Host owns the
  /// selectable list and cycles it directly with `TISSelectInputSource`, which
  /// is the previously user-validated production path.
  private func selectNextMacOSInputSource() -> Bool {
    guard Thread.isMainThread else {
      macOSInputSourceDiagnosticLog("selection_rejected reason=not_main_thread")
      return false
    }
    let selectableSources = macOSSelectableKeyboardInputSources()
    guard selectableSources.count > 1 else {
      macOSInputSourceDiagnosticLog(
        "selection_rejected reason=fewer_than_two_sources"
      )
      return false
    }

    let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
    guard let currentIndex = selectableSources.firstIndex(where: {
      CFEqual($0, current)
    }) else {
      macOSInputSourceDiagnosticLog(
        "selection_rejected reason=current_not_selectable"
      )
      return false
    }
    let next = selectableSources[(currentIndex + 1) % selectableSources.count]
    let selectionStatus = TISSelectInputSource(next)
    guard selectionStatus == noErr else {
      macOSInputSourceDiagnosticLog("Input-source selection failed status=\(selectionStatus)")
      return false
    }
    return true
  }

  private func macOSInputSourceDiagnosticLog(_ message: String) {
#if CPP_LOG_AVAILABLE
    guard let emit = macOSCppLogEmit else { return }
    "RD_INPUT_SOURCE_NATIVE".withCString { tag in
      message.withCString { message in
        emit(2, tag, message)
      }
    }
#endif
  }

  private func macOSSystemShortcutLog(_ message: String) {
#if CPP_LOG_AVAILABLE
    guard let emit = macOSCppLogEmit else { return }
    "RD_SYSTEM_SHORTCUT_NATIVE".withCString { tag in
      message.withCString { emit(2, tag, $0) }
    }
#endif
  }

  /// Capture retries can occur once per second while a remote view remains
  /// eligible. Preserve the first occurrence of each state/reason, rather
  /// than flooding diagnostic storage with identical lines.
  private func reportMacOSInputSourceCaptureDiagnostic(_ message: String) {
    guard macOSInputSourceCaptureLastDiagnostic != message else { return }
    macOSInputSourceCaptureLastDiagnostic = message
    macOSInputSourceDiagnosticLog(message)
  }

  private func macOSHidUsageDiagnostic(_ usage: UInt64) -> String {
    String(format: "0x%llX", usage)
  }

  /// The log contains only mapping identities and counts, never user input.
  private func macOSUserKeyMappingDiagnostic(
    _ mapping: MacOSUserKeyMapping?
  ) -> String {
    guard let mapping else { return "unreadable" }
    if mapping.isEmpty { return "empty" }
    let entries = mapping.map { item -> String in
      let source = item[Self.macOSUserKeyMappingSourceKey]
        .map(macOSHidUsageDiagnostic) ?? "missing"
      let destination = item[Self.macOSUserKeyMappingDestinationKey]
        .map(macOSHidUsageDiagnostic) ?? "missing"
      return "\(source)->\(destination)"
    }.joined(separator: ",")
    return "count=\(mapping.count)[\(entries)]"
  }

  /// IOHID may reorder independent UserKeyMapping entries when it writes them
  /// back. Ordering is not part of this user preference's semantics; every
  /// source/destination pair must still match exactly.
  private func macOSUserKeyMappingsEqual(
    _ lhs: MacOSUserKeyMapping?,
    _ rhs: MacOSUserKeyMapping
  ) -> Bool {
    guard let lhs, lhs.count == rhs.count else { return false }
    return macOSUserKeyMappingEntries(lhs) == macOSUserKeyMappingEntries(rhs)
  }

  /// A successful IOHID write with a strict-readback failure can leave only a
  /// subset of the mapping behind. That subset contains no user-owned entries
  /// outside the transaction, so it is safe to roll back immediately. A
  /// readback with an unfamiliar entry is treated as a possible user/tool edit
  /// and remains protected by the journal rather than being overwritten.
  private func macOSUserKeyMappingIsSubset(
    _ candidate: MacOSUserKeyMapping?,
    of expected: MacOSUserKeyMapping
  ) -> Bool {
    guard let candidate else { return false }
    let candidateEntries = Set(macOSUserKeyMappingEntries(candidate))
    let expectedEntries = Set(macOSUserKeyMappingEntries(expected))
    return candidateEntries.isSubset(of: expectedEntries)
  }

  private func macOSUserKeyMappingEntries(
    _ mapping: MacOSUserKeyMapping
  ) -> [String] {
    mapping.map { item in
      let source = item[Self.macOSUserKeyMappingSourceKey]
        .map(macOSHidUsageDiagnostic) ?? "missing"
      let destination = item[Self.macOSUserKeyMappingDestinationKey]
        .map(macOSHidUsageDiagnostic) ?? "missing"
      return "\(source)->\(destination)"
    }.sorted()
  }

  private func handleTrackpadScroll(_ event: NSEvent) {
    guard event.hasPreciseScrollingDeltas else { return }
    if flutterView?.window !== event.window {
      flutterView = registrar?.view ?? registrar?.viewController?.view
    }
    guard let flutterView, event.window === flutterView.window else { return }

    let isMomentum = event.momentumPhase.rawValue != 0
    let eventPhase = isMomentum ? event.momentumPhase : event.phase
    guard eventPhase.rawValue != 0 else { return }

    let point = flutterView.convert(event.locationInWindow, from: nil)
    let flutterY = flutterView.isFlipped
      ? point.y
      : flutterView.bounds.height - point.y
    methodChannel?.invokeMethod(
      "onTrackpadScroll",
      arguments: [
        "x": point.x,
        "y": flutterY,
        // AppKit reports gesture direction; the plugin API uses page direction.
        "dx": -event.scrollingDeltaX,
        "dy": -event.scrollingDeltaY,
        "phase": trackpadScrollPhaseName(eventPhase),
        "isMomentum": isMomentum,
      ]
    )
  }

  private func trackpadScrollPhaseName(_ phase: NSEvent.Phase) -> String {
    if phase.contains(.cancelled) { return "cancelled" }
    if phase.contains(.ended) { return "ended" }
    if phase.contains(.began) { return "began" }
    if phase.contains(.mayBegin) { return "mayBegin" }
    if phase.contains(.stationary) { return "stationary" }
    if phase.contains(.changed) { return "changed" }
    return "none"
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startTrackpadScrollCapture":
      result(startTrackpadScrollCapture())
    case "stopTrackpadScrollCapture":
      stopTrackpadScrollCapture()
      result(nil)
    case "acknowledgeMacOSSystemShortcutCapture":
      guard let arguments = call.arguments as? [String: Any], let owner = arguments["owner"] as? String,
            let challenge = arguments["challenge"] as? Int else { result(nil); return }
      systemShortcutCapture.acknowledge(owner:owner,challenge:challenge)
      result(nil)
    case "setMacOSSystemShortcutCapture":
      guard let arguments = call.arguments as? [String: Any], let owner = arguments["owner"] as? String,
            let enabled = arguments["enabled"] as? Bool else { result(false); return }
      systemShortcutCapture.updateView(registrar?.view ?? registrar?.viewController?.view)
      result(systemShortcutCapture.set(owner: owner, enabled: enabled))
    case "startMacOSGlobeKeyProbe":
      result(startMacOSGlobeKeyProbe())
    case "stopMacOSGlobeKeyProbe":
      result(stopMacOSGlobeKeyProbe())
    case "selectNextMacOSInputSource":
      result(selectNextMacOSInputSource())
    default: result(FlutterMethodNotImplemented)
    }
  }
}
