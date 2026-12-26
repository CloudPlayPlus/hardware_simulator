import FlutterMacOS
import Cocoa
import XCTest

@testable import hardware_simulator

// This demonstrates a simple unit test of the Swift portion of this plugin's implementation.
//
// See https://developer.apple.com/documentation/xctest for more information about using XCTest.

class RunnerTests: XCTestCase {

  func testNativeHostSubmissionOnWorker() {
    let backend = MacHostBackend()
    let point = CGPoint(x: 30, y: 40)
    var events = [String]()
    backend.mouse.displayBounds = { id in
      id == 42 ? CGRect(x: 0, y: 0, width: 101, height: 101) : nil
    }
    backend.mouse.locationForTesting = { point }
    backend.mouse.postForTesting = { type, location, clicks in
      XCTAssertFalse(Thread.isMainThread)
      if type == .leftMouseDragged { XCTAssertEqual(location, CGPoint(x: 30.25, y: 39.5)) }
      events.append("mouse-\(type.rawValue)-\(clicks)")
    }
    backend.keyboard.keyboardPostForTesting = { _, down, _, _ in
      events.append(down ? "key-down" : "key-up")
    }
    backend.wheel.postForTesting = { event in
      XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventMomentumPhase),
                     Int64(CGMomentumScrollPhase.end.rawValue))
      events.append("wheel")
    }
    backend.track(1)
    let done = expectation(description: "按提交顺序完成")
    DispatchQueue.global().async {
      XCTAssertEqual(backend.moveAbsolute(0.3, y: 0.4, display: 7), 0)
      XCTAssertEqual(backend.moveAbsolute(0.3, y: 0.4, display: 42), 1)
      backend.key(0xa0, down: true)
      backend.button(1, down: true, session: 1, display: 42)
      backend.moveRelative(0.25, y: -0.5, display: 42)
      backend.button(1, down: false, session: 1, display: 42)
      backend.button(1, down: true, session: 1, display: 42)
      backend.button(1, down: false, session: 1, display: 42)
      backend.scroll(0, y: 0, precise: true, phase: 5, momentum: true)
      backend.key(0xa0, down: false)
      done.fulfill()
    }
    wait(for: [done], timeout: 3)
    XCTAssertEqual(events, ["mouse-5-0", "key-down", "mouse-1-1", "mouse-6-0",
                            "mouse-2-1", "mouse-1-2", "mouse-2-2", "wheel", "key-up"])
    XCTAssertEqual(backend.releasePoint(1), point)
    backend.forget(1)
    XCTAssertNil(backend.releasePoint(1))
  }

  func testLoginWindowCannotOpenNativeDesktopInput() {
    let plugin = HardwareSimulatorPlugin(session: .loginWindow)
    var replied = false
    plugin.handle(FlutterMethodCall(methodName: "openNativeHostInput", arguments: true)) {
      XCTAssertNil($0)
      replied = true
    }
    XCTAssertTrue(replied)
  }

  private typealias KeyMapping = [[String: UInt64]]
  private let sourceKey = "HIDKeyboardModifierMappingSrc"
  private let destinationKey = "HIDKeyboardModifierMappingDst"
  private var capsLockRemapLeasePath: String!

  override func setUp() {
    super.setUp()
    capsLockRemapLeasePath = NSTemporaryDirectory()
      .appending("hardware-simulator-caps-lock-\(UUID().uuidString).lock")
    ViewerInputCapture.macOSCapsLockRemapLeaseFilePathForTesting =
      capsLockRemapLeasePath
    ViewerInputCapture.resetMacOSGlobeKeyProbeCapsLockRemapForTesting()
  }

  override func tearDown() {
    ViewerInputCapture.resetMacOSGlobeKeyProbeCapsLockRemapForTesting()
    ViewerInputCapture.macOSCapsLockRemapLeaseFilePathForTesting = nil
    if let capsLockRemapLeasePath {
      try? FileManager.default.removeItem(atPath: capsLockRemapLeasePath)
    }
    super.tearDown()
  }

  private func globeMapping() -> [String: UInt64] {
    [
      sourceKey: ViewerInputCapture.macOSCapsLockHidUsageForTesting,
      destinationKey: ViewerInputCapture.macOSGlobeRemappedF20HidUsageForTesting,
    ]
  }

  private func plugin(
    mapping: KeyMapping,
    writesSucceed: @escaping () -> Bool = { true }
  ) -> (plugin: HardwareSimulatorPlugin, currentMapping: () -> KeyMapping) {
    let plugin = HardwareSimulatorPlugin()
    var currentMapping = mapping
    plugin.router.capture.macOSUserKeyMappingReaderForTesting = { currentMapping }
    plugin.router.capture.macOSUserKeyMappingWriterForTesting = { nextMapping in
      guard writesSucceed() else { return false }
      currentMapping = nextMapping
      return true
    }
    return (plugin, { currentMapping })
  }

  func testCapsLockRemapHasOneLiveOwnerAcrossPluginInstances() {
    let original: KeyMapping = []
    let first = plugin(mapping: original)
    XCTAssertTrue(first.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertTrue(first.plugin.router.capture.ownsMacOSGlobeKeyProbeCapsLockRemapForTesting)
    XCTAssertEqual(first.currentMapping(), [globeMapping()])

    let second = plugin(mapping: first.currentMapping())
    second.plugin.router.capture.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()
    XCTAssertEqual(second.currentMapping(), [globeMapping()])
    XCTAssertFalse(second.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())

    XCTAssertTrue(first.plugin.router.capture.restoreMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(first.currentMapping(), original)
    first.plugin.router.capture.abandonMacOSGlobeKeyProbeCapsLockRemapForTesting()

    let third = plugin(mapping: original)
    XCTAssertTrue(third.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(third.currentMapping(), [globeMapping()])
    XCTAssertTrue(third.plugin.router.capture.restoreMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(third.currentMapping(), original)
  }

  func testCapsWriteWithMissingReadbackRollsBackBeforeCaptureCanArm() {
    let original: KeyMapping = []
    let subject = plugin(mapping: original)
    var currentMapping = original
    var writeCount = 0
    subject.plugin.router.capture.macOSUserKeyMappingReaderForTesting = { currentMapping }
    subject.plugin.router.capture.macOSUserKeyMappingWriterForTesting = { nextMapping in
      writeCount += 1
      if writeCount == 1 {
        currentMapping = []
      } else {
        currentMapping = nextMapping
      }
      return true
    }

    XCTAssertFalse(
      subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting()
    )
    XCTAssertEqual(writeCount, 2)
    XCTAssertEqual(currentMapping, original)
  }

  func testNonInputSourceFnActionIsNotEligibleForCapture() {
    let subject = plugin(mapping: [])
    subject.plugin.router.capture.macOSFnUsageTypeReaderForTesting = { 2 }

    XCTAssertFalse(subject.plugin.router.capture.macOSFnInputSourceSwitchEnabledForTesting())
  }

  func testCapsCaptureDoesNotConsumeAnUnrelatedUserF20Mapping() {
    let unrelatedF20Mapping: KeyMapping = [[
      sourceKey: 0x700000029, // Escape
      destinationKey: ViewerInputCapture.macOSGlobeRemappedF20HidUsageForTesting,
    ]]
    let subject = plugin(mapping: unrelatedF20Mapping)

    XCTAssertFalse(
      subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting()
    )
    XCTAssertEqual(subject.currentMapping(), unrelatedF20Mapping)
  }

  func testCapsLockRemapCrashRecoveryWaitsForPriorOwnerToReleaseLease() {
    let original: KeyMapping = []
    let crashedOwner = plugin(mapping: original)
    XCTAssertTrue(
      crashedOwner.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting()
    )
    XCTAssertEqual(crashedOwner.currentMapping(), [globeMapping()])

    let recovery = plugin(mapping: crashedOwner.currentMapping())
    recovery.plugin.router.capture.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()
    XCTAssertEqual(recovery.currentMapping(), [globeMapping()])

    crashedOwner.plugin.router.capture.abandonMacOSGlobeKeyProbeCapsLockRemapForTesting()
    recovery.plugin.router.capture.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()
    XCTAssertEqual(recovery.currentMapping(), original)
    XCTAssertFalse(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testCapsLockRemapKeepsJournalWhenTeardownWriteFails() {
    let original: KeyMapping = []
    var writesSucceed = true
    let subject = plugin(mapping: original) { writesSucceed }
    XCTAssertTrue(subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(subject.currentMapping(), [globeMapping()])

    writesSucceed = false
    XCTAssertFalse(subject.plugin.router.capture.restoreMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(subject.currentMapping(), [globeMapping()])
    XCTAssertTrue(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )

    writesSucceed = true
    subject.plugin.router.capture.abandonMacOSGlobeKeyProbeCapsLockRemapForTesting()
    let retry = plugin(mapping: subject.currentMapping())
    retry.plugin.router.capture.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()
    XCTAssertEqual(retry.currentMapping(), original)
    XCTAssertFalse(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testCapsLockRemapDoesNotChangeSystemMappingWhenJournalSyncFails() {
    let original: KeyMapping = []
    let subject = plugin(mapping: original)
    var systemMappingWrites = 0
    subject.plugin.router.capture.macOSUserKeyMappingWriterForTesting = { _ in
      systemMappingWrites += 1
      return true
    }
    subject.plugin.router.capture.macOSCapsLockRemapStateSynchronizerForTesting = { false }

    XCTAssertFalse(subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(systemMappingWrites, 0)
    XCTAssertEqual(subject.currentMapping(), original)
    XCTAssertFalse(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testEmptyLiveMappingDiscardsUnreadableLegacyRecoveryJournal() {
    let original: KeyMapping = []
    let owner = plugin(mapping: original)
    XCTAssertTrue(owner.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(owner.currentMapping(), [globeMapping()])

    // Reproduce the bad state left by the rejected Fn Top Case → F20 build:
    // the durable record cannot be decoded, but a later cleanup already made
    // the global mapping empty. Recovery must not keep this stale record as a
    // permanent capture blocker.
    UserDefaults.standard.set(
      Data("legacy-unreadable".utf8),
      forKey: ViewerInputCapture.macOSCapsLockRemapStateKey
    )
    UserDefaults.standard.synchronize()
    owner.plugin.router.capture.abandonMacOSGlobeKeyProbeCapsLockRemapForTesting()

    let recovery = plugin(mapping: original)
    recovery.plugin.router.capture.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()

    XCTAssertEqual(recovery.currentMapping(), original)
    XCTAssertFalse(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
    XCTAssertTrue(recovery.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(recovery.currentMapping(), [globeMapping()])
  }

  func testNonemptyLiveMappingKeepsUnreadableLegacyRecoveryJournal() {
    let userMapping: KeyMapping = [[
      sourceKey: 0x700000029, // Escape
      destinationKey: 0x700000035, // Grave accent
    ]]
    let subject = plugin(mapping: userMapping)
    UserDefaults.standard.set(
      Data("legacy-unreadable".utf8),
      forKey: ViewerInputCapture.macOSCapsLockRemapStateKey
    )
    UserDefaults.standard.synchronize()

    subject.plugin.router.capture.recoverMacOSGlobeKeyProbeCapsLockRemapForTesting()

    XCTAssertEqual(subject.currentMapping(), userMapping)
    XCTAssertTrue(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testCapsLockRemapPersistsJournalBeforeChangingSystemMapping() {
    let original: KeyMapping = []
    let subject = plugin(mapping: original)
    var journalWasPresentAtFirstSystemWrite = false
    subject.plugin.router.capture.macOSUserKeyMappingWriterForTesting = { _ in
      journalWasPresentAtFirstSystemWrite =
        ViewerInputCapture.macOSCapsLockRemapStateDataForTesting != nil
      return false
    }

    XCTAssertFalse(subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertTrue(journalWasPresentAtFirstSystemWrite)
  }

  func testCapsLockRemapKeepsJournalWhenTeardownReadbackDisagrees() {
    let original: KeyMapping = []
    let subject = plugin(mapping: original)
    XCTAssertTrue(subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(subject.currentMapping(), [globeMapping()])

    var returnStaleMappingOnNextRead = true
    let stableMapping = subject.currentMapping()
    subject.plugin.router.capture.macOSUserKeyMappingReaderForTesting = {
      if returnStaleMappingOnNextRead {
        returnStaleMappingOnNextRead = false
        return stableMapping
      }
      return stableMapping
    }
    subject.plugin.router.capture.macOSUserKeyMappingWriterForTesting = { _ in true }

    XCTAssertFalse(subject.plugin.router.capture.restoreMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertTrue(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testStreamExitStopsF20CaptureBeforeBackgroundMappingRestore() {
    let original: KeyMapping = []
    var writesSucceed = true
    let subject = plugin(mapping: original) { writesSucceed }
    XCTAssertTrue(subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertTrue(subject.plugin.router.capture.ownsMacOSGlobeKeyProbeCapsLockRemapForTesting)
    XCTAssertEqual(subject.currentMapping(), [globeMapping()])

    writesSucceed = false
    XCTAssertFalse(subject.plugin.router.capture.stopMacOSGlobeKeyProbeForTesting())
    XCTAssertTrue(subject.plugin.router.capture.ownsMacOSGlobeKeyProbeCapsLockRemapForTesting)
    XCTAssertEqual(subject.currentMapping(), [globeMapping()])
    XCTAssertTrue(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )

    // Restore work is independent of stream exit. Once IOHID is available it
    // can be completed without re-arming a remote capture path.
    writesSucceed = true
    XCTAssertTrue(subject.plugin.router.capture.restoreMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertFalse(subject.plugin.router.capture.ownsMacOSGlobeKeyProbeCapsLockRemapForTesting)
    XCTAssertEqual(subject.currentMapping(), original)
    XCTAssertFalse(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testPluginDeinitDoesNotQueueWeakRecoveryWork() {
    let original: KeyMapping = []
    var writesSucceed = true
    var currentMapping = original
    weak var releasedPlugin: HardwareSimulatorPlugin?

    do {
      let subject = HardwareSimulatorPlugin()
      releasedPlugin = subject
      subject.router.capture.macOSUserKeyMappingReaderForTesting = { currentMapping }
      subject.router.capture.macOSUserKeyMappingWriterForTesting = { nextMapping in
        guard writesSucceed else { return false }
        currentMapping = nextMapping
        return true
      }
      XCTAssertTrue(subject.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
      XCTAssertEqual(currentMapping, [globeMapping()])

      // This is the exact failure mode from the macOS crash report: teardown
      // cannot restore immediately. Prior code scheduled a DispatchWorkItem
      // with `[weak self]` from `deinit`, which aborts in objc weak registration.
      writesSucceed = false
    }

    XCTAssertNil(releasedPlugin)
    XCTAssertTrue(ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting)
    // The example Runner also registers a live plugin. Prevent its window-focus
    // observer from recovering our mock journal while this test pumps AppKit.
    let lease = open(capsLockRemapLeasePath, O_RDWR)
    guard lease >= 0 else { return XCTFail("Missing test lease") }
    defer { _ = close(lease) }
    XCTAssertEqual(flock(lease, LOCK_EX | LOCK_NB), 0)
    // Give a wrongly queued main-runloop callback a chance to fire. The fixed
    // teardown neither crashes nor schedules one, and leaves the journal for
    // crash/startup recovery rather than leaving a dangling object callback.
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(currentMapping, [globeMapping()])
    XCTAssertTrue(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testTerminationStopRestoresOwnedCapsLockMapping() {
    let original: KeyMapping = []
    let subject = plugin(mapping: original)
    XCTAssertTrue(subject.plugin.router.capture.enableMacOSGlobeKeyProbeCapsLockRemapForTesting())
    XCTAssertEqual(subject.currentMapping(), [globeMapping()])

    subject.plugin.router.capture.stopMacOSGlobeKeyProbeForTerminationForTesting()

    XCTAssertEqual(subject.currentMapping(), original)
    XCTAssertFalse(subject.plugin.router.capture.ownsMacOSGlobeKeyProbeCapsLockRemapForTesting)
    XCTAssertFalse(
      ViewerInputCapture.hasMacOSGlobeKeyProbeCapsLockRemapStateForTesting
    )
  }

  func testCursorDisplayOrderPrefersMainAndMirrorMasters() {
    let order = MacDisplayCoordinateMapper.cursorDisplayOrder(
      displayIds: [30, 20, 10, 30],
      mirrorTargetByDisplayId: [30: 20],
      mainDisplayId: 10
    )

    XCTAssertEqual(order, [10, 20, 30])
  }

  func testCursorDisplayOrderIsStableForIndependentDisplays() {
    let order = MacDisplayCoordinateMapper.cursorDisplayOrder(
      displayIds: [40, 20, 30],
      mirrorTargetByDisplayId: [:],
      mainDisplayId: 99
    )

    XCTAssertEqual(order, [20, 30, 40])
  }

  func testGetPlatformVersion() {
    let plugin = HardwareSimulatorPlugin()

    let call = FlutterMethodCall(methodName: "getPlatformVersion", arguments: [])

    let resultExpectation = expectation(description: "result block must be called.")
    plugin.handle(call) { result in
      XCTAssertEqual(result as! String,
                     "macOS " + ProcessInfo.processInfo.operatingSystemVersionString)
      resultExpectation.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  func testTrackpadPointDeltaUsesLogicalInverseAtOneToOneScale() {
    XCTAssertEqual(HardwareSimulatorPlugin.nativeTrackpadPointDelta(-30), 30)
    XCTAssertEqual(HardwareSimulatorPlugin.nativeTrackpadPointDelta(30), -30)
    XCTAssertEqual(HardwareSimulatorPlugin.nativeTrackpadPointDelta(-0.1), 1)
    XCTAssertEqual(HardwareSimulatorPlugin.nativeTrackpadPointDelta(0.1), -1)
    XCTAssertEqual(HardwareSimulatorPlugin.nativeTrackpadPointDelta(0), 0)
    XCTAssertNil(HardwareSimulatorPlugin.nativeTrackpadPointDelta(.nan))
  }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  func testLoginWindowKeepsOnlyCursorImages() {
    let plugin = HardwareSimulatorPlugin(session: .loginWindow)
    let args: [String: Any] = ["callbackID": 1, "hookAll": true]
    func call(_ name: String) {
      plugin.handle(FlutterMethodCall(methodName: name, arguments: args)) { _ in }
    }
    call("hookCursorPosition")
    XCTAssertTrue(plugin.router.cursor.cursorPositionCallbacks.isEmpty)
    XCTAssertNil(plugin.router.cursor.cursorPositionMonitor)
    call("hookCursorImage")
    defer { call("unhookCursorImage") }
    XCTAssertTrue(plugin.router.cursor.cursorChangedCallbacks.contains(1))
    XCTAssertNil(plugin.router.cursor.cursorVisibilityTimer)
    XCTAssertNil(plugin.router.cursor.lastCursorVisible)
  }
#endif

  func testCursorMonitorIncludesButtonTransitions() {
    let plugin = HardwareSimulatorPlugin()

    XCTAssertTrue(plugin.router.cursor.cursorMonitorMask.contains(.leftMouseDown))
    XCTAssertTrue(plugin.router.cursor.cursorMonitorMask.contains(.leftMouseUp))
    XCTAssertTrue(plugin.router.cursor.cursorMonitorMask.contains(.rightMouseDown))
    XCTAssertTrue(plugin.router.cursor.cursorMonitorMask.contains(.rightMouseUp))
    XCTAssertTrue(plugin.router.cursor.cursorMonitorMask.contains(.otherMouseDown))
    XCTAssertTrue(plugin.router.cursor.cursorMonitorMask.contains(.otherMouseUp))
    XCTAssertEqual(CursorMonitor.cursorTransitionProbeDelaysMs, [16, 50])
  }

  func testCursorTransitionProbesRemainForStoreAndInactiveSeedProducer() {
    XCTAssertTrue(CursorMonitor.shouldScheduleCursorTransitionProbes(
      isDmgDistribution: false,
      cursorSeedProducerActive: true
    ))
    XCTAssertTrue(CursorMonitor.shouldScheduleCursorTransitionProbes(
      isDmgDistribution: true,
      cursorSeedProducerActive: false
    ))
  }

  func testDmgActiveSeedProducerReplacesCursorTransitionProbes() {
    XCTAssertFalse(CursorMonitor.shouldScheduleCursorTransitionProbes(
      isDmgDistribution: true,
      cursorSeedProducerActive: true
    ))
  }

  func testScreenCaptureSeedCallbackRefreshesOnlyWithTextureHooks() {
    let plugin = HardwareSimulatorPlugin()
    var refreshes = 0
    plugin.router.cursor.cursorSeedRefreshHandlerForTesting = {
      refreshes += 1
    }

    plugin.router.cursor.handleScreenCaptureCursorSeedChanged()
    XCTAssertEqual(refreshes, 0)

    plugin.router.cursor.cursorChangedCallbacks.insert(41)
    plugin.router.cursor.handleScreenCaptureCursorSeedChanged()
    XCTAssertEqual(refreshes, 1)
  }

  func testScreenCaptureSeedCallbacksReachEveryLivePluginInstance() {
    HardwareSimulatorPlugin.resetRegisteredInstancesForTesting()
    defer { HardwareSimulatorPlugin.resetRegisteredInstancesForTesting() }

    let first = HardwareSimulatorPlugin()
    let second = HardwareSimulatorPlugin()
    let refreshed = expectation(description: "all plugin instances refresh")
    refreshed.expectedFulfillmentCount = 2
    for plugin in [first, second] {
      plugin.router.cursor.cursorChangedCallbacks.insert(41)
      plugin.router.cursor.cursorSeedRefreshHandlerForTesting = { refreshed.fulfill() }
      HardwareSimulatorPlugin.registerInstanceForTesting(plugin)
    }

    HardwareSimulatorPlugin.screenCaptureCursorSeedProducerDidChange(true)
    HardwareSimulatorPlugin.screenCaptureCursorSeedDidChange()
    wait(for: [refreshed], timeout: 1)

    XCTAssertTrue(first.router.cursor.cursorSeedProducerActiveForTesting)
    XCTAssertTrue(second.router.cursor.cursorSeedProducerActiveForTesting)
  }

  func testCursorHotSpotUsesBitmapRepresentationScale() {
    let hotSpot = CursorMonitor.cursorHotSpotInPixels(
      NSPoint(x: 7.5, y: 4),
      pixelWidth: 64,
      pixelHeight: 48,
      pointSize: NSSize(width: 32, height: 24)
    )

    XCTAssertEqual(hotSpot.x, 15)
    XCTAssertEqual(hotSpot.y, 8)
  }

  func testCursorHotSpotClampsInvalidCoordinates() {
    let hotSpot = CursorMonitor.cursorHotSpotInPixels(
      NSPoint(x: -2, y: CGFloat.nan),
      pixelWidth: 64,
      pixelHeight: 64,
      pointSize: .zero
    )

    XCTAssertEqual(hotSpot.x, 0)
    XCTAssertEqual(hotSpot.y, 0)
  }

  func testCapsLockDownTogglesAlphaShiftAndSanitizesInheritedFlags() throws {
    let inheritedFlags: CGEventFlags = [
      .maskShift,
      .maskSecondaryFn,
      .maskNumericPad,
    ]

    let enabledFlags = try XCTUnwrap(
      HardwareSimulatorPlugin.capsLockFlagsForKeyEvent(
        currentFlags: inheritedFlags,
        isDown: true
      )
    )
    XCTAssertTrue(enabledFlags.contains(.maskAlphaShift))
    XCTAssertTrue(enabledFlags.contains(.maskShift))
    XCTAssertFalse(enabledFlags.contains(.maskSecondaryFn))
    XCTAssertFalse(enabledFlags.contains(.maskNumericPad))

    let disabledFlags = try XCTUnwrap(
      HardwareSimulatorPlugin.capsLockFlagsForKeyEvent(
        currentFlags: enabledFlags,
        isDown: true
      )
    )
    XCTAssertFalse(disabledFlags.contains(.maskAlphaShift))
    XCTAssertTrue(disabledFlags.contains(.maskShift))
  }

  func testCapsLockReleaseDoesNotCreateAnotherStateChange() {
    let flags = HardwareSimulatorPlugin.capsLockFlagsForKeyEvent(
      currentFlags: [.maskAlphaShift],
      isDown: false
    )

    XCTAssertNil(flags)
  }

  func testKeyPressCommandAAndRelease() {
    let plugin = HardwareSimulatorPlugin()
    var events: [(key: CGKeyCode, down: Bool, flags: CGEventFlags)] = []
    plugin.router.keyboard.keyboardPostForTesting = { key, down, flags, repeating in
      if !repeating { events.append((key, down, flags)) }
    }
    let replies = expectation(description: "KeyPress replies")
    replies.expectedFulfillmentCount = 5
    for (code, down) in [(0x5B, true), (0x41, true), (0x41, true), (0x41, false), (0x5B, false)] {
      let call = FlutterMethodCall(methodName: "KeyPress", arguments: ["code": code, "isDown": down])
      plugin.handle(call) { result in
        XCTAssertNil(result)
        replies.fulfill()
      }
    }
    // Clear replies on main after the keyboard queue has drained.
    let drained = expectation(description: "keyboard queue drained")
    plugin.handle(FlutterMethodCall(methodName: "clearAllPressedEvents", arguments: nil)) { result in
      XCTAssertNil(result)
      XCTAssertEqual(events.map { $0.key }, [0x37, 0, 0, 0x37])
      XCTAssertEqual(events.map { $0.down }, [true, true, false, false])
      XCTAssertEqual(events.map { $0.flags }, [.maskCommand, .maskCommand, .maskCommand, []])
      drained.fulfill()
    }
    waitForExpectations(timeout: 2)
  }

  func testRepeatCannotSurviveReleaseRepressOrClear() {
    let plugin = HardwareSimulatorPlugin()
    var events: [String] = []
    var ticks: [() -> Void] = []
    plugin.router.keyboard.keyboardPostForTesting = { _, down, _, repeating in
      events.append(repeating ? "repeat" : (down ? "down" : "up"))
    }
    plugin.router.keyboard.captureRepeatForTesting = { ticks.append($0) }
    func key(_ down: Bool) {
      plugin.handle(FlutterMethodCall(methodName: "KeyPress",
          arguments: ["code": 0x41, "isDown": down])) { XCTAssertNil($0) }
    }
    func clear() {
      let done = expectation(description: "clear")
      plugin.handle(FlutterMethodCall(methodName: "clearAllPressedEvents", arguments: nil)) {
        XCTAssertNil($0)
        done.fulfill()
      }
      waitForExpectations(timeout: 2)
    }
    key(true)
    key(false)
    key(true)
    plugin.router.keyboard.drainForTesting()
    guard ticks.count == 2 else { return XCTFail("Expected two timer generations") }
    ticks[0]()
    plugin.router.keyboard.drainForTesting()
    XCTAssertEqual(events, ["down", "up", "down"])
    ticks[1]()
    clear()
    ticks[1]()
    clear()
    XCTAssertEqual(events, ["down", "up", "down", "repeat", "up"])
  }

  func testDragClampingAndReleaseWithoutPosition() {
    let plugin = HardwareSimulatorPlugin()
    var point: CGPoint? = CGPoint(x: 4, y: 4)
    plugin.router.mouse.locationForTesting = { point }
    plugin.router.mouse.displayBounds = { _ in CGRect(x: 0, y: 0, width: 100, height: 100) }
    var types: [CGEventType] = []
    plugin.router.mouse.postForTesting = { type, location, _ in
      types.append(type)
      XCTAssertTrue((0..<100).contains(location.x))
    }
    func send(_ method: String, _ args: [String: Any]) {
      plugin.handle(FlutterMethodCall(methodName: method, arguments: args)) { XCTAssertNil($0) }
    }
    send("mousePress", ["buttonId": 1, "isDown": true])
    send("mouseMoveR", ["screenId": 7, "x": 200.0, "y": 1.0])
    point = nil
    send("mousePress", ["buttonId": 1, "isDown": false])
    send("mouseMoveA", ["screenId": 7, "x": 0.5, "y": 0.5])
    XCTAssertEqual(types, [.leftMouseDown, .leftMouseDragged, .mouseMoved])
  }

  func testTrackpadAndMomentumUseSeparatePhases() {
    let plugin = HardwareSimulatorPlugin()
    var events: [CGEvent] = []
    plugin.router.scroll.postForTesting = { events.append($0) }
    for momentum in [false, true] {
      let args: [String: Any] = ["dx": 2.0, "dy": -3.0, "phase": "changed", "isMomentum": momentum]
      plugin.handle(FlutterMethodCall(methodName: "trackpadScroll", arguments: args)) { XCTAssertNil($0) }
    }
    XCTAssertEqual(events.map { $0.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) }, [3, 3])
    XCTAssertEqual(events.map { $0.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) }, [-2, -2])
    XCTAssertEqual(events.map { $0.getIntegerValueField(.scrollWheelEventScrollPhase) },
                   [Int64(CGScrollPhase.changed.rawValue), 0])
    XCTAssertEqual(events.map { $0.getIntegerValueField(.scrollWheelEventMomentumPhase) },
                   [0, Int64(CGMomentumScrollPhase.continuous.rawValue)])
  }

  func testDisplayRoutingPreservesDistributionBoundary() {
    let plugin = HardwareSimulatorPlugin()
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    HardwareSimulatorPlugin.registerInstanceForTesting(plugin)
    defer { HardwareSimulatorPlugin.resetRegisteredInstancesForTesting() }
    let update = HardwareSimulatorPlugin.streamDisplayUpdater()
    XCTAssertNil(update(CGMainDisplayID(), .foldPixels(1920, 1080)))
#else
    var replies: [Int] = []
    plugin.handle(FlutterMethodCall(methodName: "createDisplay", arguments: nil)) {
      if let value = $0 as? Int { replies.append(value) }
    }
    XCTAssertEqual(replies, [-1])
#endif
  }

  func testViewerStopLeavesHostKeyHeldUntilShutdown() {
    var events: [Bool] = []
    autoreleasepool {
      let plugin = HardwareSimulatorPlugin()
      plugin.router.keyboard.keyboardPostForTesting = { _, down, _, _ in events.append(down) }
      let args: [String: Any] = ["code": 0x5B, "isDown": true]
      plugin.handle(FlutterMethodCall(methodName: "KeyPress", arguments: args)) { XCTAssertNil($0) }
      plugin.router.keyboard.drainForTesting()
      plugin.handle(FlutterMethodCall(methodName: "stopMacOSGlobeKeyProbe", arguments: nil)) { _ in }
      XCTAssertEqual(events, [true])
    }
    XCTAssertEqual(events, [true, false])
  }

  func testPendingReplyIsReleasedWithRouter() {
    weak var retained: NSObject?
    autoreleasepool {
      let plugin = HardwareSimulatorPlugin()
      let marker = NSObject()
      retained = marker
      plugin.handle(FlutterMethodCall(methodName: "clearAllPressedEvents", arguments: nil)) { [marker] _ in
        XCTFail("Late reply after teardown: \(marker)")
      }
      plugin.router.keyboard.drainForTesting()
    }
    XCTAssertNil(retained)
  }

  func testCursorSubscriptionsReplyExactlyOnce() {
    let plugin = HardwareSimulatorPlugin()
    for method in ["hookCursorImage", "hookCursorPosition",
                   "unhookCursorImage", "unhookCursorPosition"] {
      var replies = 0
      let args: [String: Any] = ["callbackID": 42, "hookAll": false]
      plugin.handle(FlutterMethodCall(methodName: method, arguments: args)) {
        XCTAssertNil($0, method)
        replies += 1
      }
      XCTAssertEqual(replies, 1, method)
    }
  }

  func testRepeatedCursorLockBalancesVisibilityAndMonitorOnExit() throws {
    var changes: [Bool] = []
    weak var released: CursorMonitor?
    do {
      let plugin = HardwareSimulatorPlugin()
      let cursor = plugin.router.cursor
      released = cursor
      cursor.setSystemLockForTesting = { changes.append($0) }
      func call(_ name: String) {
        var replies = 0
        plugin.handle(FlutterMethodCall(methodName: name, arguments: nil)) {
          XCTAssertNil($0)
          replies += 1
        }
        XCTAssertEqual(replies, 1)
      }
      call("lockCursor")
      let first = try XCTUnwrap(cursor.localMonitorForTesting)
      call("lockCursor")
      XCTAssertTrue(first === cursor.localMonitorForTesting)
      XCTAssertEqual(changes, [true])
      call("unlockCursor")
      call("unlockCursor")
      XCTAssertNil(cursor.localMonitorForTesting)
      XCTAssertEqual(changes, [true, false])
      call("lockCursor")
    }
    XCTAssertNil(released)
    XCTAssertEqual(changes, [true, false, true, false])
  }

  func testCursorUnsubscribeRepliesOnceEvenWhenAlreadyRemoved() {
    let plugin = HardwareSimulatorPlugin()
    for method in ["unhookCursorImage", "unhookCursorPosition"] {
      var replies = 0
      plugin.handle(FlutterMethodCall(methodName: method, arguments: ["callbackID": 42])) {
        XCTAssertNil($0)
        replies += 1
      }
      XCTAssertEqual(replies, 1)
    }
  }

  func testSkydiveHelpersDoNotInheritOrReleaseRemoteCommand() throws {
    let plugin = HardwareSimulatorPlugin()
    var remote: [CGEventFlags] = []
    plugin.router.keyboard.keyboardPostForTesting = { _, _, flags, repeating in
      if !repeating { remote.append(flags) }
    }
    func key(_ code: Int, _ down: Bool) {
      let args: [String: Any] = ["code": code, "isDown": down]
      plugin.handle(FlutterMethodCall(methodName: "KeyPress", arguments: args)) { XCTAssertNil($0) }
      plugin.router.keyboard.drainForTesting()
    }
    key(0x5B, true)
    let shift = try XCTUnwrap(HardwareSimulatorPlugin.macKeyCode(forWindowsKey: 0xA0))
    XCTAssertEqual(HardwareSimulatorPlugin.keyboardFlagsForPressedKeyCodes([shift]), .maskShift)
    XCTAssertFalse(HardwareSimulatorPlugin.performMacOSTextInput(""))
    key(0x41, true)
    XCTAssertTrue(HardwareSimulatorPlugin.keyboardFlagsForPressedKeyCodes([]).isEmpty)
    key(0x41, false)
    key(0x5B, false)
    XCTAssertEqual(remote, [.maskCommand, .maskCommand, .maskCommand, []])
  }

  func testUnknownMethodAndInvalidTouchKeepTheirOriginalReplies() {
    let plugin = HardwareSimulatorPlugin()
    var replies = 0
    plugin.handle(FlutterMethodCall(methodName: "keyPress", arguments: nil)) {
      XCTAssertNil($0)
      replies += 1
    }
    plugin.handle(FlutterMethodCall(methodName: "prepareMacOSNativeTouch", arguments: [:])) {
      XCTAssertEqual($0 as? Bool, false)
      replies += 1
    }
    XCTAssertEqual(replies, 2)
  }

  func testShutdownReleasesOnlyButtonsStillDragging() {
    var types: [CGEventType] = []
    autoreleasepool {
      let plugin = HardwareSimulatorPlugin()
      plugin.router.mouse.locationForTesting = { CGPoint(x: 4, y: 4) }
      plugin.router.mouse.postForTesting = { type, _, _ in types.append(type) }
      for (id, down) in [(1, true), (3, true), (1, false)] {
        let args: [String: Any] = ["buttonId": id, "isDown": down]
        plugin.handle(FlutterMethodCall(methodName: "mousePress", arguments: args)) { XCTAssertNil($0) }
      }
    }
    XCTAssertEqual(types, [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp])
  }

  func testKeyPressRejectsMissingDirection() {
    let call = FlutterMethodCall(methodName: "KeyPress", arguments: ["code": 0x41])
    let reply = expectation(description: "invalid KeyPress")
    HardwareSimulatorPlugin().handle(call) { result in
      XCTAssertEqual((result as? FlutterError)?.code, "BAD_ARGS")
      reply.fulfill()
    }
    waitForExpectations(timeout: 1)
  }

  func testInjectedKeyboardFlagsUseRemoteModifierState() {
    let flags = HardwareSimulatorPlugin.keyboardFlagsForPressedKeyCodes(
      [0x36, 0x38, 0x3B]
    )

    XCTAssertFalse(flags.contains(.maskAlphaShift))
    XCTAssertTrue(flags.contains(.maskCommand))
    XCTAssertTrue(flags.contains(.maskShift))
    XCTAssertTrue(flags.contains(.maskControl))
    XCTAssertFalse(flags.contains(.maskAlternate))
    XCTAssertFalse(flags.contains(.maskSecondaryFn))
    XCTAssertFalse(flags.contains(.maskNumericPad))
  }

  func testInjectedKeyboardFlagsClearReleasedRemoteModifiers() {
    let flags = HardwareSimulatorPlugin.keyboardFlagsForPressedKeyCodes([])

    XCTAssertFalse(flags.contains(.maskCommand))
    XCTAssertFalse(flags.contains(.maskControl))
  }

  func testInjectedKeyboardFlagsUseOnlyRemoteCapsLockState() {
    let disabled = HardwareSimulatorPlugin.keyboardFlagsForPressedKeyCodes([])
    XCTAssertFalse(disabled.contains(.maskAlphaShift))

    let enabled = HardwareSimulatorPlugin.keyboardFlagsForPressedKeyCodes(
      [],
      capsLockEnabled: true
    )
    XCTAssertTrue(enabled.contains(.maskAlphaShift))
  }

  func testMacTextInputObserverOnlyUsesFocusedElementChanges() {
    XCTAssertEqual(
      MacTextInput.macTextInputNotificationNames,
      [kAXFocusedUIElementChangedNotification as String]
    )
  }

  func testMacTextInputClassifiesEditableAndSecureFields() {
    let ordinary = MacTextInput.macTextInputDecision(
      for: MacOSTextInputTraits(
        role: kAXTextFieldRole as String,
        subrole: nil,
        enabled: true,
        editable: true,
        valueSettable: true
      )
    )
    XCTAssertTrue(ordinary.active)
    XCTAssertEqual(ordinary.secure, false)

    let secure = MacTextInput.macTextInputDecision(
      for: MacOSTextInputTraits(
        role: kAXTextFieldRole as String,
        subrole: kAXSecureTextFieldSubrole as String,
        enabled: true,
        editable: true,
        valueSettable: false
      )
    )
    XCTAssertTrue(secure.active)
    XCTAssertEqual(secure.secure, true)
  }

  func testMacTextInputRejectsDisabledReadOnlyAndNonTextElements() {
    let disabled = MacTextInput.macTextInputDecision(
      for: MacOSTextInputTraits(
        role: kAXTextAreaRole as String,
        subrole: nil,
        enabled: false,
        editable: true,
        valueSettable: true
      )
    )
    XCTAssertFalse(disabled.active)
    XCTAssertNil(disabled.secure)

    let readOnly = MacTextInput.macTextInputDecision(
      for: MacOSTextInputTraits(
        role: kAXTextFieldRole as String,
        subrole: nil,
        enabled: true,
        editable: false,
        valueSettable: false
      )
    )
    XCTAssertFalse(readOnly.active)

    let button = MacTextInput.macTextInputDecision(
      for: MacOSTextInputTraits(
        role: kAXButtonRole as String,
        subrole: nil,
        enabled: true,
        editable: nil,
        valueSettable: false
      )
    )
    XCTAssertFalse(button.active)
  }

  func testMacTextInputValidatesCommittedUnicodeAtomically() {
    XCTAssertEqual(
      MacTextInput.validatedMacOSTextInputCodeUnits("你好 👋"),
      Array("你好 👋".utf16)
    )
    XCTAssertNil(MacTextInput.validatedMacOSTextInputCodeUnits(""))
    XCTAssertNil(MacTextInput.validatedMacOSTextInputCodeUnits("a\nb"))
    XCTAssertNil(MacTextInput.validatedMacOSTextInputCodeUnits("\u{7f}"))
    XCTAssertNil(
      MacTextInput.validatedMacOSTextInputCodeUnits(
        String(repeating: "界", count: 1366)
      )
    )
  }

  func testCursorEncodingPrefersImagePointSize() throws {
    let plugin = HardwareSimulatorPlugin()
    let bitmapRep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: 64,
      pixelsHigh: 48,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    ))
    let image = NSImage(size: NSSize(width: 32, height: 24))
    image.addRepresentation(bitmapRep)
    bitmapRep.size = NSSize(width: 64, height: 48)

    let encoded = try XCTUnwrap(plugin.router.cursor.encodeCursorBitmap(
      image: image,
      hotSpot: NSPoint(x: 7.5, y: 4),
      systemCursorId: 32513
    ))
    let bytes = [UInt8](encoded.payload)

    XCTAssertEqual(bytes.count, 29 + 64 * 48 * 4)
    XCTAssertEqual(bytes[0], 9)
    XCTAssertEqual(readUInt32BE(bytes, offset: 1), 64)
    XCTAssertEqual(readUInt32BE(bytes, offset: 5), 48)
    XCTAssertEqual(readUInt32BE(bytes, offset: 9), 15)
    XCTAssertEqual(readUInt32BE(bytes, offset: 13), 8)
    XCTAssertEqual(readUInt32BE(bytes, offset: 17), encoded.hash)
    XCTAssertEqual(readUInt32LE(bytes, offset: 21), 32513)
    XCTAssertEqual(
      Float32(bitPattern: readUInt32LE(bytes, offset: 25)),
      2.0
    )

    let custom = try XCTUnwrap(plugin.router.cursor.encodeCursorBitmap(
      image: image,
      hotSpot: NSPoint(x: 7.5, y: 4),
      systemCursorId: 0
    ))
    XCTAssertNotEqual(custom.hash, encoded.hash)
  }

  func testCursorDevicePixelRatioFallsBackAndClamps() {
    XCTAssertEqual(
      CursorMonitor.cursorDevicePixelRatio(
        pixelWidth: 64,
        pixelHeight: 48,
        pointSize: NSSize(width: 32, height: 24)
      ),
      2
    )
    XCTAssertEqual(
      CursorMonitor.cursorDevicePixelRatio(
        pixelWidth: 64,
        pixelHeight: 48,
        pointSize: .zero
      ),
      1
    )
  }

  func testSystemCursorMetadataRequiresMatchingHotSpot() {
    let hasher = CursorHasher()
    XCTAssertEqual(hasher.systemCursorId(for: .arrow), 32512)

    let custom = NSCursor(
      image: NSCursor.arrow.image,
      hotSpot: NSPoint(
        x: NSCursor.arrow.hotSpot.x + 1,
        y: NSCursor.arrow.hotSpot.y
      )
    )
    XCTAssertNil(hasher.systemCursorId(for: custom))
  }

  func testCursorImageSignatureIncludesEncodedHotSpotAndSystemCursorId() throws {
    let image = try makeCursorImage(alphaValues: [255, 255, 255, 255])
    let base = CursorMonitor.cursorImageSignature(
      image: image,
      imageHash: "same-bitmap",
      hotSpot: .zero,
      systemCursorId: 32512
    )
    let differentHotSpot = CursorMonitor.cursorImageSignature(
      image: image,
      imageHash: "same-bitmap",
      hotSpot: NSPoint(x: 1, y: 0),
      systemCursorId: 32512
    )
    let differentSystemCursor = CursorMonitor.cursorImageSignature(
      image: image,
      imageHash: "same-bitmap",
      hotSpot: .zero,
      systemCursorId: 32513
    )

    XCTAssertNotEqual(base, differentHotSpot)
    XCTAssertNotEqual(base, differentSystemCursor)
  }

  func testCursorImageSignatureNormalizesEquivalentHotSpots() throws {
    let image = try makeCursorImage(alphaValues: [255, 255, 255, 255])
    let signature = CursorMonitor.cursorImageSignature(
      image: image,
      imageHash: "same-bitmap",
      hotSpot: NSPoint(x: CGFloat.nan, y: CGFloat.infinity),
      systemCursorId: nil
    )
    let normalized = CursorMonitor.cursorImageSignature(
      image: image,
      imageHash: "same-bitmap",
      hotSpot: .zero,
      systemCursorId: nil
    )
    let negative = CursorMonitor.cursorImageSignature(
      image: image,
      imageHash: "same-bitmap",
      hotSpot: NSPoint(x: -1, y: -2),
      systemCursorId: nil
    )

    XCTAssertEqual(signature, normalized)
    XCTAssertEqual(negative, normalized)
    XCTAssertEqual([signature: 1][normalized], 1)
  }

  func testCursorVisibilityEvidenceOnlyChangesWithBitmap() {
    XCTAssertFalse(CursorMonitor.cursorBitmapChangedForVisibility(
      previousImageHash: "same-bitmap",
      currentImageHash: "same-bitmap"
    ))
    XCTAssertTrue(CursorMonitor.cursorBitmapChangedForVisibility(
      previousImageHash: "old-bitmap",
      currentImageHash: "new-bitmap"
    ))
  }

  func testCursorVisibilityTreatsFullyTransparentBitmapAsHidden() throws {
    let image = try makeCursorImage(alphaValues: [0, 0, 0, 0])

    XCTAssertEqual(
      CursorMonitor.cursorImageIsFullyTransparent(image),
      true
    )
  }

  func testCursorVisibilityTreatsAnyNonzeroAlphaAsVisible() throws {
    let image = try makeCursorImage(alphaValues: [0, 0, 1, 0])

    XCTAssertEqual(
      CursorMonitor.cursorImageIsFullyTransparent(image),
      false
    )
  }

  func testCursorVisibilityTreatsOpaqueBitmapWithoutAlphaAsVisible() throws {
    let bitmapRep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: 1,
      pixelsHigh: 1,
      bitsPerSample: 8,
      samplesPerPixel: 3,
      hasAlpha: false,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    ))
    let image = NSImage(size: NSSize(width: 1, height: 1))
    image.addRepresentation(bitmapRep)

    XCTAssertEqual(
      CursorMonitor.cursorImageIsFullyTransparent(image),
      false
    )
  }

  func testCursorVisibilityCombinesWindowServerAndBitmapSignals() {
    XCTAssertFalse(CursorMonitor.combinedCursorVisibility(
      windowServerVisible: false,
      cursorImageIsFullyTransparent: false
    ))
    XCTAssertFalse(CursorMonitor.combinedCursorVisibility(
      windowServerVisible: false,
      cursorImageIsFullyTransparent: true
    ))
    XCTAssertFalse(CursorMonitor.combinedCursorVisibility(
      windowServerVisible: true,
      cursorImageIsFullyTransparent: true
    ))
    XCTAssertTrue(CursorMonitor.combinedCursorVisibility(
      windowServerVisible: true,
      cursorImageIsFullyTransparent: false
    ))
    XCTAssertTrue(CursorMonitor.combinedCursorVisibility(
      windowServerVisible: true,
      cursorImageIsFullyTransparent: nil
    ))
  }

  func testCursorVisibilityKeepsNontransparentTextureEvidenceWhileGetterIsStale() {
    let result = CursorMonitor.reconciledCursorVisibility(
      windowServerVisible: false,
      previousWindowServerVisible: false,
      cursorTextureProvesVisible: true,
      cursorImageIsFullyTransparent: false
    )

    XCTAssertTrue(result.visible)
    XCTAssertTrue(result.cursorTextureProvesVisible)
  }

  func testCursorVisibilityLetsTransparentTextureOverrideVisibleEvidence() {
    let result = CursorMonitor.reconciledCursorVisibility(
      windowServerVisible: false,
      previousWindowServerVisible: false,
      cursorTextureProvesVisible: true,
      cursorImageIsFullyTransparent: true
    )

    XCTAssertFalse(result.visible)
    XCTAssertFalse(result.cursorTextureProvesVisible)
  }

  func testCursorVisibilityUsesNewWindowServerHiddenTransition() {
    let textureUpdate = CursorMonitor.reconciledCursorVisibility(
      windowServerVisible: false,
      previousWindowServerVisible: true,
      cursorTextureProvesVisible: true,
      cursorImageIsFullyTransparent: false
    )

    XCTAssertFalse(textureUpdate.visible)
    XCTAssertFalse(textureUpdate.cursorTextureProvesVisible)

    let followingPoll = CursorMonitor.reconciledCursorVisibility(
      windowServerVisible: false,
      previousWindowServerVisible: false,
      cursorTextureProvesVisible: textureUpdate.cursorTextureProvesVisible,
      cursorImageIsFullyTransparent: false
    )

    XCTAssertFalse(followingPoll.visible)
    XCTAssertFalse(followingPoll.cursorTextureProvesVisible)
  }

  func testCursorVisibilityClearsTextureEvidenceWhenGetterRecovers() {
    let result = CursorMonitor.reconciledCursorVisibility(
      windowServerVisible: true,
      previousWindowServerVisible: false,
      cursorTextureProvesVisible: true,
      cursorImageIsFullyTransparent: false
    )

    XCTAssertTrue(result.visible)
    XCTAssertFalse(result.cursorTextureProvesVisible)
  }

  private func makeCursorImage(alphaValues: [UInt8]) throws -> NSImage {
    let bitmapRep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: alphaValues.count,
      pixelsHigh: 1,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    ))
    let bitmapData = try XCTUnwrap(bitmapRep.bitmapData)
    let bytesPerPixel = bitmapRep.bitsPerPixel / 8
    let alphaOffset = bitmapRep.bitmapFormat.contains(.alphaFirst)
      ? 0
      : bytesPerPixel - 1
    for (x, alpha) in alphaValues.enumerated() {
      bitmapData[x * bytesPerPixel + alphaOffset] = alpha
    }
    let image = NSImage(
      size: NSSize(width: alphaValues.count, height: 1)
    )
    image.addRepresentation(bitmapRep)
    return image
  }

  private func readUInt32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
    bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt32($1) }
  }

  private func readUInt32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
    UInt32(bytes[offset]) |
      (UInt32(bytes[offset + 1]) << 8) |
      (UInt32(bytes[offset + 2]) << 16) |
      (UInt32(bytes[offset + 3]) << 24)
  }

}
