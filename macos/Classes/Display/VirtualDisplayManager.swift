import Cocoa
import FlutterMacOS

final class VirtualDisplayManager {
  private let displayBoundsCacheLock = NSLock()
  private var displayBoundsCache: [Int: CGRect] = [:]
  private var cursorDisplayOrderCache: [Int] = []
  private var displayBoundsCacheObserver: NSObjectProtocol?
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  private let macVirtualDisplayQueueKey = DispatchSpecificKey<Void>()
  private let macVirtualDisplayQueue = DispatchQueue(
    label: "com.cloudplayplus.hardware-simulator.virtual-display"
  )
  private var macVirtualDisplaySessions: [Int: MacVirtualDisplaySession] = [:]
  private var macCreationGuards: [Int: MacDisplayBurstGuard] = [:]
  private var macDisplayConfigurationBackup: [MacDisplayBackupItem]? = nil
  private var macLastVirtualDisplayError: String? = nil
  private var macSkyLightHandle: UnsafeMutableRawPointer?
  private var macTerminationObserver: NSObjectProtocol?
  private lazy var macSLSDisplayConfig = MacSLSDisplayConfig.load(
    using: { [weak self] in self?.loadMacSkyLight() }
  )
  private let macVirtualDisplaySerialBase = 0x4350_5600
  private let macVirtualDisplaySerialMax = 0x4350_56ff
  private let macCustomDisplayConfigsKey =
    "com.cloudplayplus.hardware_simulator.macos.custom_display_configs"
  private let macHelperName = "cloudplayplus_vd_helper"
#endif

  init() {
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    macVirtualDisplayQueue.setSpecific(key: macVirtualDisplayQueueKey, value: ())
#endif
  }

  deinit {
    if let displayBoundsCacheObserver {
      NotificationCenter.default.removeObserver(displayBoundsCacheObserver)
    }
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    if let macTerminationObserver {
      NotificationCenter.default.removeObserver(macTerminationObserver)
    }
    restoreMacDisplaysBeforeExit()
    if let macSkyLightHandle { dlclose(macSkyLightHandle) }
#endif
  }

  func startDisplayBoundsCache() {
      refreshDisplayBoundsCache()
      displayBoundsCacheObserver = NotificationCenter.default.addObserver(
          forName: NSApplication.didChangeScreenParametersNotification,
          object: nil,
          queue: .main
      ) { [weak self] _ in
          self?.refreshDisplayBoundsCache()
      }
  }

  private func refreshDisplayBoundsCache() {
      let displayIds: [CGDirectDisplayID]
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
      displayIds = enabledMacDisplayIds()
#else
      displayIds = onlineMacDisplayIds()
#endif
      var updated: [Int: CGRect] = [:]
      var mirrorTargets: [Int: Int] = [:]
      for displayId in displayIds {
          let bounds = CGDisplayBounds(displayId)
          guard !bounds.isNull && !bounds.isEmpty else {
              continue
          }
          let nativeDisplayId = Int(displayId)
          updated[nativeDisplayId] = bounds
          mirrorTargets[nativeDisplayId] = Int(CGDisplayMirrorsDisplay(displayId))
      }
      let cursorOrder = MacDisplayCoordinateMapper.cursorDisplayOrder(
          displayIds: Array(updated.keys),
          mirrorTargetByDisplayId: mirrorTargets,
          mainDisplayId: Int(CGMainDisplayID())
      )
      displayBoundsCacheLock.lock()
      displayBoundsCache = updated
      cursorDisplayOrderCache = cursorOrder
      displayBoundsCacheLock.unlock()
  }

  func displayTopologySnapshot() -> (bounds: [Int: CGRect], cursorOrder: [Int]) {
      displayBoundsCacheLock.lock()
      defer { displayBoundsCacheLock.unlock() }
      return (displayBoundsCache, cursorDisplayOrderCache)
  }

  private func onlineMacDisplayIds(limit: Int = 32) -> [CGDirectDisplayID] {
      var displayIds = Array<CGDirectDisplayID>(repeating: 0, count: limit)
      var displayCount: UInt32 = 0
      let error = CGGetOnlineDisplayList(
          UInt32(displayIds.count),
          &displayIds,
          &displayCount
      )
      guard error == .success else {
          return []
      }
      return Array(displayIds.prefix(min(Int(displayCount), displayIds.count)))
  }

  private func basicMacDisplayList() -> [[String: Any]] {
      let mainDisplayId = CGMainDisplayID()
      return NSScreen.screens.enumerated().compactMap { index, screen in
          guard let displayId = displayId(for: screen) else {
              return nil
          }
          let bounds = CGDisplayBounds(displayId)
          let refreshRate = CGDisplayCopyDisplayMode(displayId)?.refreshRate ?? 0
          let displayName: String
          if #available(macOS 10.15, *) {
              displayName = screen.localizedName
          } else {
              displayName = "Display \(displayId)"
          }
          return [
              "index": index,
              "width": CGDisplayPixelsWide(displayId),
              "height": CGDisplayPixelsHigh(displayId),
              "refreshRate": refreshRate.isFinite && refreshRate > 0
                  ? Int(refreshRate.rounded())
                  : 60,
              "isVirtual": false,
              "displayName": displayName,
              "deviceName": "\(displayId)",
              "active": CGDisplayIsActive(displayId) != 0,
              "displayUid": Int(displayId),
              "rawScreenId": Int(displayId),
              "orientation": 0,
              "left": Int(bounds.minX.rounded()),
              "top": Int(bounds.minY.rounded()),
              "right": Int(bounds.maxX.rounded()),
              "bottom": Int(bounds.maxY.rounded()),
              "isPrimary": displayId == mainDisplayId,
          ]
      }
  }

  private func displayId(for screen: NSScreen) -> CGDirectDisplayID? {
      guard let number = screen.deviceDescription[
          NSDeviceDescriptionKey("NSScreenNumber")
      ] as? NSNumber else {
          return nil
      }
      return CGDirectDisplayID(number.uint32Value)
  }

  func displayBounds(nativeDisplayId: Int) -> CGRect? {
      displayBoundsCacheLock.lock()
      defer { displayBoundsCacheLock.unlock() }
      return displayBoundsCache[nativeDisplayId]
  }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  private struct MacVirtualDisplayConfig: Hashable {
    let width: Int
    let height: Int
    let refreshRate: Int
  }

  private struct MacVirtualDisplaySession {
    let process: Process
    let input: Pipe
    let output: Pipe
    let serial: Int
    let restricted: Bool
    var configs: [MacVirtualDisplayConfig]
    var modeGuard = MacDisplayBurstGuard()
  }

  private struct MacDisplayBackupItem {
    let displayId: CGDirectDisplayID
    let mode: CGDisplayMode?
    let origin: CGPoint
    let mirrorTarget: CGDirectDisplayID
  }

  private struct MacSLSDisplayConfig {
    typealias ConfigureEnabledFn = @convention(c) (
      CGDisplayConfigRef?,
      CGDirectDisplayID,
      Bool
    ) -> CGError
    typealias GetDisplayListFn = @convention(c) (
      UInt32,
      UnsafeMutablePointer<CGDirectDisplayID>?,
      UnsafeMutablePointer<UInt32>?
    ) -> CGError

    let configureEnabled: ConfigureEnabledFn
    let getDisplayList: GetDisplayListFn

    static func load(
      using loadSkyLight: () -> UnsafeMutableRawPointer?
    ) -> MacSLSDisplayConfig? {
      guard let handle = loadSkyLight() else {
        return nil
      }

      func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let pointer = dlsym(handle, name) else {
          return nil
        }
        return unsafeBitCast(pointer, to: type)
      }

      guard
        let configureEnabled = symbol(
          "SLSConfigureDisplayEnabled",
          as: ConfigureEnabledFn.self
        ) ?? symbol("CGSConfigureDisplayEnabled", as: ConfigureEnabledFn.self),
        let getDisplayList =
          symbol("SLSGetDisplayList", as: GetDisplayListFn.self)
          ?? symbol("CGSGetDisplayList", as: GetDisplayListFn.self)
      else {
        return nil
      }

      return MacSLSDisplayConfig(
        configureEnabled: configureEnabled,
        getDisplayList: getDisplayList
      )
    }
  }

  func loadMacSkyLight() -> UnsafeMutableRawPointer? {
    if let macSkyLightHandle {
      return macSkyLightHandle
    }
    let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    guard let handle = dlopen(path, RTLD_NOW) else {
      return nil
    }
    macSkyLightHandle = handle
    return handle
  }

  private func clearMacDisplayError() {
    macLastVirtualDisplayError = nil
  }

  private func macCGErrorDescription(_ error: CGError) -> String {
    return "CGError(\(error.rawValue))"
  }

  private func completeMacDisplayConfiguration(
    _ config: CGDisplayConfigRef,
    reason: String
  ) -> Bool {
    let completeError = CGCompleteDisplayConfiguration(config, .forSession)
    guard completeError == .success else {
      return setMacDisplayError(
        "CGCompleteDisplayConfiguration(\(reason)) failed: \(macCGErrorDescription(completeError))"
      )
    }
    return true
  }

  @discardableResult
  private func setMacDisplayError(_ message: String) -> Bool {
    macLastVirtualDisplayError = message
    NSLog("CloudPlayPlus macOS display: %@", message)
    return false
  }

  func registerMacTerminationObserver() {
    guard macTerminationObserver == nil else {
      return
    }
    macTerminationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.restoreMacDisplaysBeforeExit()
    }
  }

  private func restoreMacDisplaysBeforeExit() {
    withMacVirtualDisplayProcesses {
      if macDisplayConfigurationBackup != nil {
        _ = restoreMacDisplayConfiguration()
      }
      terminateAllMacVirtualDisplays()
    }
  }

  private func macHelperURL() -> URL? {
    return Bundle.main.bundleURL
      .appendingPathComponent("Contents")
      .appendingPathComponent("MacOS")
      .appendingPathComponent(macHelperName)
  }

  private func macVirtualDisplayFailure() -> String? {
    guard #available(macOS 14.0, *),
          loadMacSkyLight() != nil,
          NSClassFromString("CGVirtualDisplay") != nil else {
      return "virtual_display_unavailable"
    }
    guard let helper = macHelperURL(), FileManager.default.isExecutableFile(atPath: helper.path) else {
      return "virtual_display_helper_failed"
    }
    return nil
  }

  private func macDefaultDisplayConfig() -> MacVirtualDisplayConfig {
    return MacVirtualDisplayConfig(width: 1920, height: 1080, refreshRate: 60)
  }

  private func macCommonDisplayConfigs(
    refreshRate: Int = 60
  ) -> [MacVirtualDisplayConfig] {
    return [
      MacVirtualDisplayConfig(width: 1280, height: 720, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 1366, height: 768, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 1600, height: 900, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 1600, height: 1200, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 1920, height: 1080, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 1920, height: 1200, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 2560, height: 1080, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 2560, height: 1440, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 3440, height: 1440, refreshRate: refreshRate),
      MacVirtualDisplayConfig(width: 3840, height: 2160, refreshRate: refreshRate),
    ]
  }

  private func macVirtualDisplayConfig(
    from raw: [String: Any]
  ) -> MacVirtualDisplayConfig? {
    guard
      let width = raw["width"] as? Int,
      let height = raw["height"] as? Int,
      let refreshRate = raw["refreshRate"] as? Int,
      width > 0,
      height > 0,
      refreshRate > 0
    else {
      return nil
    }
    return MacVirtualDisplayConfig(
      width: width,
      height: height,
      refreshRate: refreshRate
    )
  }

  private func macVirtualDisplayConfig(
    from raw: [String: Int]
  ) -> MacVirtualDisplayConfig? {
    guard
      let width = raw["width"],
      let height = raw["height"],
      let refreshRate = raw["refreshRate"],
      width > 0,
      height > 0,
      refreshRate > 0
    else {
      return nil
    }
    return MacVirtualDisplayConfig(
      width: width,
      height: height,
      refreshRate: refreshRate
    )
  }

  private func macCreateDisplayConfigs(
    primary: MacVirtualDisplayConfig,
    rawConfigs: [[String: Any]]?
  ) -> [MacVirtualDisplayConfig] {
    var configs: [MacVirtualDisplayConfig] = []
    var seen = Set<MacVirtualDisplayConfig>()
    func append(_ config: MacVirtualDisplayConfig) {
      guard !seen.contains(config) else {
        return
      }
      seen.insert(config)
      configs.append(config)
    }

    append(primary)
    if let rawConfigs, !rawConfigs.isEmpty {
      for raw in rawConfigs {
        guard let config = macVirtualDisplayConfig(from: raw) else {
          continue
        }
        append(config)
      }
      return configs
    }

    for config in macCommonDisplayConfigs(refreshRate: primary.refreshRate) {
      append(config)
    }
    for raw in macCustomDisplayConfigs().prefix(5) {
      guard let config = macVirtualDisplayConfig(from: raw) else {
        continue
      }
      append(config)
    }
    return configs
  }

  private func readMacHelperLine(from output: Pipe, timeout: DispatchTime) -> String? {
    let handle = output.fileHandleForReading
    let semaphore = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var data = Data()
    var finished = false

    handle.readabilityHandler = { readableHandle in
      let chunk = readableHandle.availableData
      lock.lock()
      defer { lock.unlock() }
      guard !finished else {
        return
      }
      if chunk.isEmpty {
        finished = true
        semaphore.signal()
        return
      }
      data.append(chunk)
      if data.contains(0x0A) {
        finished = true
        semaphore.signal()
      }
    }

    let status = semaphore.wait(timeout: timeout)
    handle.readabilityHandler = nil
    if status == .timedOut {
      return nil
    }

    lock.lock()
    let captured = data
    lock.unlock()
    return String(data: captured, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func macCustomDisplayConfigs() -> [[String: Int]] {
    guard
      let raw = UserDefaults.standard.array(forKey: macCustomDisplayConfigsKey)
        as? [[String: Any]]
    else {
      return []
    }
    return raw.compactMap { item in
      guard
        let width = item["width"] as? Int,
        let height = item["height"] as? Int,
        let refreshRate = item["refreshRate"] as? Int,
        width > 0,
        height > 0,
        refreshRate > 0
      else {
        return nil
      }
      return [
        "width": width,
        "height": height,
        "refreshRate": refreshRate,
      ]
    }
  }

  private func setMacCustomDisplayConfigs(_ configs: [[String: Any]]) -> Bool {
    let sanitized = configs.compactMap { item -> [String: Int]? in
      let width = item["width"] as? Int
      let height = item["height"] as? Int
      let refreshRate = item["refreshRate"] as? Int
      guard
        let width = width,
        let height = height,
        let refreshRate = refreshRate,
        width > 0,
        height > 0,
        refreshRate > 0
      else {
        return nil
      }
      return [
        "width": width,
        "height": height,
        "refreshRate": refreshRate,
      ]
    }
    let capped = sanitized.count <= 5
      ? sanitized
      : Array(sanitized.suffix(5))
    UserDefaults.standard.set(capped, forKey: macCustomDisplayConfigsKey)
    return sanitized.count == configs.count
  }

  private func withMacVirtualDisplayProcesses<T>(_ body: () -> T) -> T {
    if DispatchQueue.getSpecific(key: macVirtualDisplayQueueKey) != nil {
      return body()
    }
    return macVirtualDisplayQueue.sync(execute: body)
  }

  private func macDisplayLog(_ message: String) {
#if CPP_LOG_AVAILABLE
    guard let emit = macOSCppLogEmit else { return }
    "VIRTUAL_DISPLAY".withCString { tag in
      message.withCString { emit(2, tag, $0) }
    }
#endif
  }

  private func nextMacVirtualDisplaySerial() -> Int? {
    var usedSerials = Set(macVirtualDisplaySessions.values.map(\.serial))
    // 另一个安装渠道也可能正在用同一个槽位，不能复用还在线的身份。
    for id in onlineMacDisplayIds() where CGDisplayVendorNumber(id) == 0x4350 {
      usedSerials.insert(Int(CGDisplaySerialNumber(id)))
    }
    for slot in 1...255 {
      let serial = macVirtualDisplaySerialBase + slot
      if !usedSerials.contains(serial) {
        return serial
      }
    }
    return nil
  }

  private func spawnMacVirtualDisplay(
    width: Int,
    height: Int,
    refreshRate: Int,
    configs: [MacVirtualDisplayConfig]? = nil,
    retainModes: Bool = false
  ) -> (id: Int, failure: String?) {
    if let failure = macVirtualDisplayFailure() { return (-1, failure) }
    guard let helper = macHelperURL() else { return (-1, "virtual_display_helper_failed") }

    guard !retainModes || !macVirtualDisplaySessions.values.contains(where: { $0.restricted }),
          let serial = nextMacVirtualDisplaySerial() else {
      return (-1, "virtual_display_busy")
    }
    guard macCreationGuards[serial, default: MacDisplayBurstGuard()].admit() else {
      macDisplayLog("create cooldown serial=\(serial)")
      return (-1, "virtual_display_cooldown")
    }
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    macDisplayLog("create serial=\(serial) target=\(width)x\(height)@\(refreshRate)")
    let requested = MacVirtualDisplayConfig(
      width: width,
      height: height,
      refreshRate: refreshRate
    )
    let displayConfigs = configs ?? macCreateDisplayConfigs(
      primary: requested,
      rawConfigs: nil
    )
    process.executableURL = helper
    var arguments = [
      "\(width)",
      "\(height)",
      "\(refreshRate)",
      "\(ProcessInfo.processInfo.processIdentifier)",
      "\(serial)",
    ]
    if retainModes { arguments.append("--retain-modes") }
    arguments.append(contentsOf: displayConfigs.flatMap { config in
      [
        "\(config.width)",
        "\(config.height)",
        "\(config.refreshRate)",
      ]
    })
    process.arguments = arguments
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.standardError

    do {
      try process.run()
    } catch {
      return (-1, "virtual_display_helper_failed")
    }

    guard
      let text = readMacHelperLine(
        from: output,
        timeout: .now() + .seconds(10)
      )
    else {
      stopMacDisplayHelper(process, input: input, output: output)
      return (-1, "virtual_display_helper_failed")
    }
    guard let displayId = Int(text), displayId > 0, UInt32(exactly: displayId) != nil,
          macVirtualDisplaySessions[displayId] == nil else {
      stopMacDisplayHelper(process, input: input, output: output)
      return (-1, "virtual_display_helper_failed")
    }

    process.terminationHandler = { [weak self] finished in
      self?.macVirtualDisplayQueue.async { [weak self] in
        guard
          let session = self?.macVirtualDisplaySessions[displayId],
          session.process === finished
        else {
          return
        }
        // 意外退出也要恢复独占前的物理布局，不能等下一次串流才处理。
        _ = self?.terminateMacVirtualDisplay(displayId)
      }
    }
    withMacVirtualDisplayProcesses {
      macVirtualDisplaySessions[displayId] = MacVirtualDisplaySession(
        process: process,
        input: input,
        output: output,
        serial: serial,
        restricted: retainModes,
        configs: displayConfigs
      )
    }
    // 初始 ID 不代表尺寸已就绪；让 helper 统一完成 HiDPI / 1× 选择，
    // 再由主进程核验实际像素尺寸。失败必须回收，不能留下误报成功的显示器。
    Thread.sleep(forTimeInterval: 2.0)
    guard applyMacVirtualDisplayMode(displayId: displayId, config: requested, initial: true),
      macDisplayBackingMatches(displayId: displayId, config: requested)
    else {
      _ = terminateMacVirtualDisplay(displayId)
      return (-1, "virtual_display_mode_failed")
    }
    return (displayId, nil)
  }

  private func terminateMacVirtualDisplay(_ displayId: Int) -> Bool {
    if macDisplayConfigurationBackup?.contains(
      where: { Int($0.displayId) == displayId }
    ) == true {
      _ = restoreMacDisplayConfiguration()
    }
    let session: MacVirtualDisplaySession? = withMacVirtualDisplayProcesses {
      macVirtualDisplaySessions.removeValue(forKey: displayId)
    }
    guard let session else {
      return false
    }
    macDisplayLog("remove display=\(displayId) serial=\(session.serial)")
    stopMacDisplayHelper(session.process, input: session.input, output: session.output)
    return true
  }

  private func terminateAllMacVirtualDisplays() {
    withMacVirtualDisplayProcesses {
      for session in macVirtualDisplaySessions.values {
        stopMacDisplayHelper(session.process, input: session.input, output: session.output)
      }
      macVirtualDisplaySessions.removeAll()
    }
  }

  private func macVirtualDisplayIdsSnapshot() -> Set<Int> {
    return withMacVirtualDisplayProcesses {
      Set(macVirtualDisplaySessions.keys)
    }
  }

  private func macVirtualDisplayConfigsSnapshot(
    _ displayId: Int
  ) -> [MacVirtualDisplayConfig]? {
    withMacVirtualDisplayProcesses {
      macVirtualDisplaySessions[displayId]?.configs
    }
  }

  private func admitMacDisplayChange(_ displayId: Int) -> Bool {
    guard macVirtualDisplaySessions[displayId]?.modeGuard.admit() == true else {
      macDisplayLog("mode cooldown display=\(displayId)")
      return false
    }
    return true
  }

  private func applyMacVirtualDisplayMode(
    displayId: Int,
    config: MacVirtualDisplayConfig,
    initial: Bool = false
  ) -> Bool {
    withMacVirtualDisplayProcesses {
      guard let session = macVirtualDisplaySessions[displayId] else {
        return false
      }
      guard !session.restricted || session.configs.contains(config) else { return false }
      // 超时或断管后，迟到的 OK 不能当作下一条命令的回复。
      func discardBrokenPipe() -> Bool {
        macDisplayLog("helper unavailable display=\(displayId)")
        _ = terminateMacVirtualDisplay(displayId)
        return false
      }
      guard session.process.isRunning else { return discardBrokenPipe() }
      if !initial {
        if macDisplayBackingMatches(displayId: displayId, config: config) { return true }
        guard admitMacDisplayChange(displayId) else { return false }
      }
      macDisplayLog("mode display=\(displayId) initial=\(initial) target=\(config)")
      let command = "SET \(config.width) \(config.height) \(config.refreshRate)\n"
      guard let data = command.data(using: .utf8) else {
        return false
      }
      if #available(macOS 10.15.4, *) {
        do {
          try session.input.fileHandleForWriting.write(contentsOf: data)
        } catch {
          return discardBrokenPipe()
        }
      } else {
        session.input.fileHandleForWriting.write(data)
      }
      guard
        let response = readMacHelperLine(
          from: session.output,
          timeout: .now() + .seconds(8)
        )
      else {
        return discardBrokenPipe()
      }
      if response == "ERR" {
        macDisplayLog("mode rejected display=\(displayId) target=\(config)")
        return false
      }
      guard response == "OK \(displayId)" else { return discardBrokenPipe() }
      if !session.configs.contains(config) {
        macVirtualDisplaySessions[displayId]?.configs.append(config)
      }
      return true
    }
  }

  private func screenNameByDisplayId() -> [Int: String] {
    var names: [Int: String] = [:]
    for screen in NSScreen.screens {
      guard
        let number = screen.deviceDescription[
          NSDeviceDescriptionKey("NSScreenNumber")
        ] as? NSNumber
      else {
        continue
      }
      if #available(macOS 10.15, *) {
        names[number.intValue] = screen.localizedName
      } else {
        names[number.intValue] = "Display \(number.intValue)"
      }
    }
    return names
  }

  private func displayRefreshRate(_ mode: CGDisplayMode?) -> Int {
    guard let mode else {
      return 60
    }
    let refresh = mode.refreshRate
    if refresh.isFinite && refresh > 0 {
      return Int(refresh.rounded())
    }
    return 60
  }

  private func macDisplayBackingMatches(
    displayId: Int,
    config: MacVirtualDisplayConfig
  ) -> Bool {
    guard let mode = CGDisplayCopyDisplayMode(CGDirectDisplayID(displayId)) else {
      return false
    }
    let exactScale = (mode.width == config.width && mode.height == config.height) ||
      (mode.width * 2 == config.width && mode.height * 2 == config.height)
    return mode.isUsableForDesktopGUI() && exactScale &&
      mode.pixelWidth == config.width && mode.pixelHeight == config.height &&
      abs(mode.refreshRate - Double(config.refreshRate)) < 0.01
  }

  private func macDisplayList() -> [[String: Any]] {
    let displayIds = enabledMacDisplayIds()
    guard !displayIds.isEmpty else {
      return []
    }

    let names = screenNameByDisplayId()
    let mainId = Int(CGMainDisplayID())
    let virtualDisplayIds = macVirtualDisplayIdsSnapshot()
    return displayIds.enumerated().map { index, id in
      let displayId = Int(id)
      let mode = CGDisplayCopyDisplayMode(id)
      // Keep the reported size in the same pixel coordinate space used by
      // macDisplayConfigs() and setMacDisplayMode(). CGDisplayPixelsWide/High
      // can expose the scaled logical size for HiDPI virtual displays.
      let modeWidth = mode?.pixelWidth ?? 0
      let modeHeight = mode?.pixelHeight ?? 0
      let bounds = CGDisplayBounds(id)
      let isVirtual = virtualDisplayIds.contains(displayId)
      let name = isVirtual
        ? "CloudPlayPlus Virtual Display"
        : (names[displayId] ?? "Display \(displayId)")
      return [
        "index": index,
        "width": modeWidth > 0 ? modeWidth : CGDisplayPixelsWide(id),
        "height": modeHeight > 0 ? modeHeight : CGDisplayPixelsHigh(id),
        "refreshRate": displayRefreshRate(mode),
        "isVirtual": isVirtual,
        "displayName": name,
        "deviceName": "\(displayId)",
        "active": isMacDisplayEnabled(id),
        "displayUid": displayId,
        "rawScreenId": displayId,
        "orientation": 0,
        "left": Int(bounds.minX.rounded()),
        "top": Int(bounds.minY.rounded()),
        "right": Int(bounds.maxX.rounded()),
        "bottom": Int(bounds.maxY.rounded()),
        "isPrimary": displayId == mainId,
      ]
    }
  }

  private func macDisplayConfigs(_ displayId: CGDirectDisplayID) -> [[String: Int]] {
    var configs: [[String: Int]] = []
    if let virtualConfigs = macVirtualDisplayConfigsSnapshot(Int(displayId)) {
      configs.append(contentsOf: virtualConfigs.map { config in
        [
          "width": config.width,
          "height": config.height,
          "refreshRate": config.refreshRate,
        ]
      })
    }
    let options = [
      kCGDisplayShowDuplicateLowResolutionModes as String: true,
    ] as CFDictionary
    if let modes = CGDisplayCopyAllDisplayModes(displayId, options) as? [CGDisplayMode] {
      for mode in modes {
        let width = mode.pixelWidth > 0 ? mode.pixelWidth : mode.width
        let height = mode.pixelHeight > 0 ? mode.pixelHeight : mode.height
        let refreshRate = displayRefreshRate(mode)
        if width > 0 && height > 0 && refreshRate > 0 {
          configs.append([
            "width": width,
            "height": height,
            "refreshRate": refreshRate,
          ])
        }
      }
    }
    configs.append(contentsOf: macCustomDisplayConfigs())
    var seen = Set<String>()
    return configs.filter { item in
      let key = "\(item["width"] ?? 0)x\(item["height"] ?? 0)@\(item["refreshRate"] ?? 0)"
      if seen.contains(key) {
        return false
      }
      seen.insert(key)
      return true
    }.sorted { lhs, rhs in
      let lw = lhs["width"] ?? 0
      let rw = rhs["width"] ?? 0
      if lw != rw { return lw < rw }
      let lh = lhs["height"] ?? 0
      let rh = rhs["height"] ?? 0
      if lh != rh { return lh < rh }
      return (lhs["refreshRate"] ?? 0) < (rhs["refreshRate"] ?? 0)
    }
  }

  static func streamDisplayUpdater(_ instances: [VirtualDisplayManager])
      -> (UInt32, HardwareSimulatorPlugin.StreamDisplayChange) -> Bool? {
    return { screen, change in
      let id = Int(screen)
      for owner in instances {
        let outcome: Bool? = owner.withMacVirtualDisplayProcesses {
          guard let session = owner.macVirtualDisplaySessions[id] else { return nil }
          guard session.process.isRunning, CGDisplayIsActive(screen) != 0,
                CGDisplayIsInMirrorSet(screen) == 0 else { return false }
          switch change {
          case .foldPixels(let width, let height):
            guard session.restricted, let config = session.configs.first(where: {
              $0.width == width && $0.height == height
            }) else { return false }
            return owner.applyMacVirtualDisplayMode(displayId: id, config: config) &&
              owner.macDisplayBackingMatches(displayId: id, config: config)
          case .desktopMode(let mode):
            guard mode.isUsableForDesktopGUI(), owner.admitMacDisplayChange(id),
                  CGDisplaySetDisplayMode(screen, mode, nil) == .success,
                  let actual = CGDisplayCopyDisplayMode(screen) else { return false }
            return actual.ioDisplayModeID == mode.ioDisplayModeID &&
              actual.pixelWidth == mode.pixelWidth && actual.pixelHeight == mode.pixelHeight
          }
        }
        if let outcome { return outcome }
      }
      return nil
    }
  }

  private func setMacDisplayMode(
    displayId: Int,
    width: Int,
    height: Int,
    refreshRate: Int
  ) -> Bool {
    let cgDisplayId = CGDirectDisplayID(displayId)
    let config = MacVirtualDisplayConfig(
      width: width,
      height: height,
      refreshRate: refreshRate
    )
    if macVirtualDisplaySessions[displayId] != nil {
      return applyMacVirtualDisplayMode(displayId: displayId, config: config) &&
        macDisplayBackingMatches(displayId: displayId, config: config)
    }

    let options = [
      kCGDisplayShowDuplicateLowResolutionModes as String: true,
    ] as CFDictionary
    if let modes = CGDisplayCopyAllDisplayModes(cgDisplayId, options) as? [CGDisplayMode] {
      for mode in modes {
        let modeWidth = mode.pixelWidth > 0 ? mode.pixelWidth : mode.width
        let modeHeight = mode.pixelHeight > 0 ? mode.pixelHeight : mode.height
        let modeRefresh = displayRefreshRate(mode)
        if modeWidth == width && modeHeight == height && modeRefresh == refreshRate {
          return CGDisplaySetDisplayMode(cgDisplayId, mode, nil) == .success
        }
      }
    }

    return false
  }

  private func allMacDisplayIds(limit: Int = 32) -> [CGDirectDisplayID] {
    guard let sls = macSLSDisplayConfig else {
      setMacDisplayError("SkyLight display configuration symbols are unavailable")
      return []
    }

    var displayIds = Array<CGDirectDisplayID>(repeating: 0, count: limit)
    var displayCount: UInt32 = 0
    let error = displayIds.withUnsafeMutableBufferPointer { buffer in
      sls.getDisplayList(UInt32(buffer.count), buffer.baseAddress, &displayCount)
    }
    guard error == .success else {
      setMacDisplayError(
        "SLSGetDisplayList failed: \(macCGErrorDescription(error))"
      )
      return []
    }
    return Array(displayIds.prefix(min(Int(displayCount), displayIds.count)))
  }

  private func isMacDisplayEnabled(_ displayId: CGDirectDisplayID) -> Bool {
    return CGDisplayIsActive(displayId) != 0 ||
      CGDisplayIsInMirrorSet(displayId) != 0
  }

  private func enabledMacDisplayIds() -> [CGDirectDisplayID] {
    return allMacDisplayIds().filter(isMacDisplayEnabled)
  }

  private func isMacCloudPlayVirtualDisplay(_ displayId: CGDirectDisplayID) -> Bool {
    let serial = Int(CGDisplaySerialNumber(displayId))
    return macVirtualDisplayIdsSnapshot().contains(Int(displayId)) ||
      (serial > macVirtualDisplaySerialBase && serial <= macVirtualDisplaySerialMax)
  }

  private func isMacDisplayEnableCandidate(_ displayId: CGDirectDisplayID) -> Bool {
    if CGDisplayIsBuiltin(displayId) != 0 || isMacDisplayEnabled(displayId) {
      return true
    }
    if isMacCloudPlayVirtualDisplay(displayId) {
      return macVirtualDisplayIdsSnapshot().contains(Int(displayId))
    }
    return CGDisplayVendorNumber(displayId) != 0 ||
      CGDisplayModelNumber(displayId) != 0 ||
      CGDisplaySerialNumber(displayId) != 0
  }

  private func enableableMacDisplayIds() -> [CGDirectDisplayID] {
    return allMacDisplayIds().filter(isMacDisplayEnableCandidate)
  }

  private func unmirrorMacDisplays(_ displayIds: [CGDirectDisplayID]) -> Bool {
    var config: CGDisplayConfigRef?
    let beginError = CGBeginDisplayConfiguration(&config)
    guard beginError == .success, let config else {
      return setMacDisplayError(
        "CGBeginDisplayConfiguration(unmirror) failed: \(macCGErrorDescription(beginError))"
      )
    }

    var changed = false
    for id in displayIds {
      guard CGDisplayIsInMirrorSet(id) != 0,
        CGDisplayMirrorsDisplay(id) != 0
      else {
        continue
      }
      let error = CGConfigureDisplayMirrorOfDisplay(
        config,
        id,
        kCGNullDirectDisplay
      )
      guard error == .success else {
        CGCancelDisplayConfiguration(config)
        return setMacDisplayError(
          "CGConfigureDisplayMirrorOfDisplay(unmirror \(id)) failed: \(macCGErrorDescription(error))"
        )
      }
      changed = true
    }

    guard changed else {
      CGCancelDisplayConfiguration(config)
      return true
    }

    return completeMacDisplayConfiguration(config, reason: "unmirror")
  }

  private func configureMacDisplayEnabled(
    _ displayIds: [CGDirectDisplayID],
    enabled: (CGDirectDisplayID) -> Bool
  ) -> Bool {
    guard let sls = macSLSDisplayConfig else {
      return setMacDisplayError(
        "SkyLight display configuration symbols are unavailable"
      )
    }

    var config: CGDisplayConfigRef?
    let beginError = CGBeginDisplayConfiguration(&config)
    guard beginError == .success, let config else {
      return setMacDisplayError(
        "CGBeginDisplayConfiguration(enable) failed: \(macCGErrorDescription(beginError))"
      )
    }

    for id in displayIds {
      let shouldEnable = enabled(id)
      if isMacDisplayEnabled(id) == shouldEnable {
        continue
      }
      let enabledError = sls.configureEnabled(config, id, shouldEnable)
      guard enabledError == .success else {
        CGCancelDisplayConfiguration(config)
        return setMacDisplayError(
          "SLSConfigureDisplayEnabled(\(id), \(shouldEnable)) failed: \(macCGErrorDescription(enabledError))"
        )
      }
    }

    return completeMacDisplayConfiguration(config, reason: "enable")
  }

  private func setMacExtendMode() -> Bool {
    clearMacDisplayError()
    let displayIds = enableableMacDisplayIds()
    guard !displayIds.isEmpty else {
      return setMacDisplayError("No displays found for extend mode")
    }
    guard configureMacDisplayEnabled(displayIds, enabled: { _ in true }) else {
      return false
    }
    Thread.sleep(forTimeInterval: 0.3)

    let activeIds = activeMacDisplayIds()
    guard !activeIds.isEmpty else {
      return setMacDisplayError("No active displays after enabling extend mode")
    }
    guard unmirrorMacDisplays(activeIds) else {
      return false
    }

    var config: CGDisplayConfigRef?
    let beginError = CGBeginDisplayConfiguration(&config)
    guard beginError == .success, let config else {
      return setMacDisplayError(
        "CGBeginDisplayConfiguration(extend) failed: \(macCGErrorDescription(beginError))"
      )
    }

    let primary = activeIds.contains(CGMainDisplayID())
      ? CGMainDisplayID()
      : activeIds[0]
    let orderedIds = [primary] + activeIds.filter { $0 != primary }

    var nextX: Int32 = 0
    for id in orderedIds {
      let bounds = CGDisplayBounds(id)
      let originError = CGConfigureDisplayOrigin(config, id, nextX, 0)
      guard originError == .success else {
        CGCancelDisplayConfiguration(config)
        return setMacDisplayError(
          "CGConfigureDisplayOrigin(extend \(id)) failed: \(macCGErrorDescription(originError))"
        )
      }
      nextX += Int32(bounds.width.rounded())
    }

    guard completeMacDisplayConfiguration(config, reason: "extend") else {
      return false
    }
    macDisplayConfigurationBackup = nil
    return true
  }

  private func setMacDuplicateMode() -> Bool {
    clearMacDisplayError()
    let displayIds = enableableMacDisplayIds()
    guard displayIds.count >= 2 else {
      return setMacDisplayError("Duplicate mode needs at least two displays")
    }
    guard configureMacDisplayEnabled(displayIds, enabled: { _ in true }) else {
      return false
    }
    Thread.sleep(forTimeInterval: 0.3)

    let activeIds = activeMacDisplayIds()
    guard activeIds.count >= 2 else {
      return setMacDisplayError(
        "Duplicate mode has fewer than two active displays after enabling"
      )
    }
    let primary = activeIds.contains(CGMainDisplayID())
      ? CGMainDisplayID()
      : activeIds[0]

    var config: CGDisplayConfigRef?
    let beginError = CGBeginDisplayConfiguration(&config)
    guard beginError == .success, let config else {
      return setMacDisplayError(
        "CGBeginDisplayConfiguration(duplicate) failed: \(macCGErrorDescription(beginError))"
      )
    }

    for id in activeIds where id != primary {
      let mirrorError = CGConfigureDisplayMirrorOfDisplay(config, id, primary)
      guard mirrorError == .success else {
        CGCancelDisplayConfiguration(config)
        return setMacDisplayError(
          "CGConfigureDisplayMirrorOfDisplay(\(id) -> \(primary)) failed: \(macCGErrorDescription(mirrorError))"
        )
      }
    }

    guard completeMacDisplayConfiguration(config, reason: "duplicate") else {
      return false
    }
    guard waitForMacDuplicateTopology(primary, expectedDisplayIds: activeIds) else {
      let mirrors = enabledMacDisplayIds().map {
        "\($0)->\(CGDisplayMirrorsDisplay($0))"
      }.joined(separator: ",")
      return setMacDisplayError(
        "Timed out waiting for duplicate topology; mirrors: [\(mirrors)]"
      )
    }
    macDisplayConfigurationBackup = nil
    return true
  }

  private func setMacSingleDisplayMode(at index: Int) -> Bool {
    clearMacDisplayError()
    let displayIds = enableableMacDisplayIds()
    guard displayIds.indices.contains(index) else {
      return setMacDisplayError("Display index \(index) is unavailable")
    }
    return setMacPrimaryDisplayOnly(Int(displayIds[index]))
  }

  private func getCurrentMacMultiDisplayMode() -> Int {
    let displayIds = macDisplayConfigurationBackup?.map { $0.displayId }
      ?? allMacDisplayIds()
    let enabledIds = displayIds.filter(isMacDisplayEnabled)
    guard !enabledIds.isEmpty else {
      return 4
    }
    if enabledIds.count <= 1 {
      guard let activeId = enabledIds.first,
        let index = displayIds.firstIndex(of: activeId)
      else {
        return 1
      }
      return index == 1 ? 2 : 1
    }

    let mirroredCount = enabledIds.filter { id in
      CGDisplayMirrorsDisplay(id) != 0
    }.count
    if mirroredCount > 0 {
      return 3
    }
    return 0
  }

  private func activeMacDisplayIds(limit: Int = 32) -> [CGDirectDisplayID] {
    var displayIds = Array<CGDirectDisplayID>(repeating: 0, count: limit)
    var displayCount: UInt32 = 0
    let error = CGGetActiveDisplayList(
      UInt32(displayIds.count),
      &displayIds,
      &displayCount
    )
    guard error == .success else {
      setMacDisplayError(
        "CGGetActiveDisplayList failed: \(macCGErrorDescription(error))"
      )
      return []
    }
    return Array(displayIds.prefix(Int(displayCount)))
  }

  private func saveMacDisplayConfiguration(
    displayIds inputDisplayIds: [CGDirectDisplayID]? = nil
  ) -> Bool {
    let displayIds = inputDisplayIds ?? activeMacDisplayIds()
    guard !displayIds.isEmpty else {
      return setMacDisplayError("No displays available to save configuration")
    }

    macDisplayConfigurationBackup = displayIds.map { displayId in
      let bounds = CGDisplayBounds(displayId)
      return MacDisplayBackupItem(
        displayId: displayId,
        // helper 替换模式列表后，旧引用会失效。临时屏随租约释放，只还原布局。
        mode: macVirtualDisplaySessions[Int(displayId)] == nil ? CGDisplayCopyDisplayMode(displayId) : nil,
        origin: bounds.origin,
        mirrorTarget: CGDisplayMirrorsDisplay(displayId)
      )
    }
    return true
  }

  private func waitForMacMainDisplay(
    _ displayId: CGDirectDisplayID,
    timeout: TimeInterval = 1
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      if CGMainDisplayID() == displayId || CGDisplayIsMain(displayId) != 0 {
        return true
      }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    return false
  }

  private func waitForMacPrimaryOnlyTopology(
    _ displayId: CGDirectDisplayID,
    timeout: TimeInterval = 1.5
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      let enabledIds = enabledMacDisplayIds()
      if enabledIds.count == 1 && enabledIds.first == displayId {
        return true
      }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    return false
  }

  private func waitForMacDuplicateTopology(
    _ primaryDisplayId: CGDirectDisplayID,
    expectedDisplayIds: [CGDirectDisplayID],
    timeout: TimeInterval = 1.5
  ) -> Bool {
    let expected = Set(expectedDisplayIds)
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      let enabledIds = enabledMacDisplayIds()
      let enabled = Set(enabledIds)
      let allExpectedEnabled = expected.isSubset(of: enabled)
      let mirroredDisplays = enabledIds.filter { id in
        id != primaryDisplayId && CGDisplayMirrorsDisplay(id) == primaryDisplayId
      }
      if enabled.contains(primaryDisplayId),
        allExpectedEnabled,
        mirroredDisplays.count == enabledIds.count - 1 {
        return true
      }
      Thread.sleep(forTimeInterval: 0.1)
    } while Date() < deadline
    return false
  }

  private func setMacMainDisplay(
    _ targetDisplayId: CGDirectDisplayID,
    displayIds: [CGDirectDisplayID]
  ) -> Bool {
    guard displayIds.contains(targetDisplayId) else {
      return setMacDisplayError("Target display \(targetDisplayId) is not configurable")
    }

    let targetBounds = CGDisplayBounds(targetDisplayId)
    let deltaX = -targetBounds.origin.x
    let deltaY = -targetBounds.origin.y

    var config: CGDisplayConfigRef?
    let beginError = CGBeginDisplayConfiguration(&config)
    guard beginError == .success, let config else {
      return setMacDisplayError(
        "CGBeginDisplayConfiguration(primary) failed: \(macCGErrorDescription(beginError))"
      )
    }

    for id in displayIds {
      let bounds = CGDisplayBounds(id)
      let newX = Int32((bounds.origin.x + deltaX).rounded())
      let newY = Int32((bounds.origin.y + deltaY).rounded())
      let originError = CGConfigureDisplayOrigin(config, id, newX, newY)
      guard originError == .success else {
        CGCancelDisplayConfiguration(config)
        return setMacDisplayError(
          "CGConfigureDisplayOrigin(primary \(id)) failed: \(macCGErrorDescription(originError))"
        )
      }
    }

    guard completeMacDisplayConfiguration(config, reason: "primary") else {
      return false
    }
    guard waitForMacMainDisplay(targetDisplayId) else {
      return setMacDisplayError(
        "Timed out waiting for display \(targetDisplayId) to become main"
      )
    }
    return true
  }

  private func setMacPrimaryDisplay(_ displayId: Int) -> Bool {
    clearMacDisplayError()
    let targetDisplayId = CGDirectDisplayID(displayId)
    guard CGDisplayIsActive(targetDisplayId) != 0 else {
      return setMacDisplayError("Target display \(targetDisplayId) is not active")
    }
    return setMacMainDisplay(targetDisplayId, displayIds: activeMacDisplayIds())
  }

  private func setMacPrimaryDisplayOnly(_ displayId: Int) -> Bool {
    clearMacDisplayError()
    let previousBackup = macDisplayConfigurationBackup
    func rollbackMacDisplayConfiguration() {
      let backup = previousBackup ?? macDisplayConfigurationBackup
      macDisplayConfigurationBackup = nil
      if backup != nil {
        _ = restoreMacDisplayConfiguration(from: backup)
      }
    }

    let targetDisplayId = CGDirectDisplayID(displayId)
    let displayIds = enableableMacDisplayIds()
    guard displayIds.contains(targetDisplayId) else {
      return setMacDisplayError("Target display \(targetDisplayId) is unavailable")
    }

    guard
      (macDisplayConfigurationBackup != nil ||
        saveMacDisplayConfiguration(displayIds: displayIds.filter(isMacDisplayEnabled)))
    else {
      rollbackMacDisplayConfiguration()
      return false
    }
    guard configureMacDisplayEnabled(displayIds, enabled: { id in
      id == targetDisplayId || CGDisplayIsActive(id) != 0
    }) else {
      rollbackMacDisplayConfiguration()
      return false
    }
    Thread.sleep(forTimeInterval: 0.3)

    let activeIds = activeMacDisplayIds()
    guard activeIds.contains(targetDisplayId) else {
      rollbackMacDisplayConfiguration()
      return setMacDisplayError(
        "Target display \(targetDisplayId) is not active after enabling"
      )
    }
    guard unmirrorMacDisplays(activeIds) else {
      rollbackMacDisplayConfiguration()
      return false
    }
    guard setMacMainDisplay(targetDisplayId, displayIds: activeIds) else {
      rollbackMacDisplayConfiguration()
      return false
    }

    guard configureMacDisplayEnabled(allMacDisplayIds(), enabled: { id in
      id == targetDisplayId
    }) else {
      rollbackMacDisplayConfiguration()
      return false
    }

    Thread.sleep(forTimeInterval: 0.5)
    guard waitForMacMainDisplay(targetDisplayId) else {
      rollbackMacDisplayConfiguration()
      return setMacDisplayError(
        "Timed out waiting for display \(targetDisplayId) to remain main"
      )
    }
    guard waitForMacPrimaryOnlyTopology(targetDisplayId) else {
      let activeIds = activeMacDisplayIds().map(String.init).joined(separator: ",")
      rollbackMacDisplayConfiguration()
      return setMacDisplayError(
        "Timed out waiting for primary-only topology; active displays: [\(activeIds)]"
      )
    }
    return true
  }

  private func restoreMacDefaultDisplayConfiguration() -> Bool {
    let displayIds = enableableMacDisplayIds()
    guard !displayIds.isEmpty else {
      return setMacDisplayError("No displays found for default restore")
    }
    guard configureMacDisplayEnabled(displayIds, enabled: { _ in true }) else {
      return false
    }
    Thread.sleep(forTimeInterval: 0.3)

    let activeIds = activeMacDisplayIds()
    guard !activeIds.isEmpty else {
      return setMacDisplayError("No active displays after default restore")
    }
    guard unmirrorMacDisplays(activeIds) else {
      return false
    }

    let virtualDisplayIds = macVirtualDisplayIdsSnapshot()
    let preferredMainDisplayId: CGDirectDisplayID
    if let builtInDisplayId = activeIds.first(where: { CGDisplayIsBuiltin($0) != 0 }) {
      preferredMainDisplayId = builtInDisplayId
    } else if let physicalDisplayId = activeIds.first(
      where: { !virtualDisplayIds.contains(Int($0)) }
    ) {
      preferredMainDisplayId = physicalDisplayId
    } else {
      preferredMainDisplayId = activeIds[0]
    }
    guard setMacMainDisplay(preferredMainDisplayId, displayIds: activeIds) else {
      return false
    }
    macDisplayConfigurationBackup = nil
    return true
  }

  private func restoreMacDisplayConfiguration(
    from backupOverride: [MacDisplayBackupItem]? = nil
  ) -> Bool {
    if backupOverride == nil {
      clearMacDisplayError()
    }
    guard let backup = backupOverride ?? macDisplayConfigurationBackup else {
      return restoreMacDefaultDisplayConfiguration()
    }
    let restorableBackup = backup.filter { item in
      isMacDisplayEnableCandidate(item.displayId)
    }
    guard !restorableBackup.isEmpty else {
      return restoreMacDefaultDisplayConfiguration()
    }

    let displayIds = restorableBackup.map { $0.displayId }
    let displayIdSet = Set(displayIds)
    let restoredMainDisplayId = restorableBackup.first { item in
      abs(item.origin.x) < 1 && abs(item.origin.y) < 1
    }?.displayId ?? restorableBackup.first?.displayId

    guard configureMacDisplayEnabled(allMacDisplayIds(), enabled: { id in
      displayIdSet.contains(id)
    }) else {
      return false
    }
    Thread.sleep(forTimeInterval: 0.3)

    for item in restorableBackup {
      if let mode = item.mode {
        _ = CGDisplaySetDisplayMode(item.displayId, mode, nil)
      }
    }

    var mirrorConfig: CGDisplayConfigRef?
    let beginError = CGBeginDisplayConfiguration(&mirrorConfig)
    guard beginError == .success, let mirrorConfig else {
      return setMacDisplayError(
        "CGBeginDisplayConfiguration(restore layout) failed: \(macCGErrorDescription(beginError))"
      )
    }
    for item in restorableBackup {
      let mirrorError = CGConfigureDisplayMirrorOfDisplay(
        mirrorConfig,
        item.displayId,
        item.mirrorTarget == 0 ? kCGNullDirectDisplay : item.mirrorTarget
      )
      guard mirrorError == .success else {
        CGCancelDisplayConfiguration(mirrorConfig)
        return setMacDisplayError(
          "CGConfigureDisplayMirrorOfDisplay(restore \(item.displayId)) failed: \(macCGErrorDescription(mirrorError))"
        )
      }
      let originError = CGConfigureDisplayOrigin(
        mirrorConfig,
        item.displayId,
        Int32(item.origin.x.rounded()),
        Int32(item.origin.y.rounded())
      )
      guard originError == .success else {
        CGCancelDisplayConfiguration(mirrorConfig)
        return setMacDisplayError(
          "CGConfigureDisplayOrigin(restore \(item.displayId)) failed: \(macCGErrorDescription(originError))"
        )
      }
    }
    guard completeMacDisplayConfiguration(mirrorConfig, reason: "restore layout") else {
      return false
    }

    if let restoredMainDisplayId,
      !waitForMacMainDisplay(restoredMainDisplayId, timeout: 1.5) {
      return setMacDisplayError(
        "Timed out waiting for restored main display \(restoredMainDisplayId)"
      )
    }

    if backupOverride == nil {
      macDisplayConfigurationBackup = nil
    }
    Thread.sleep(forTimeInterval: 0.5)
    return true
  }
#endif

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    case "initParsecVdd":
      if let failure = macVirtualDisplayFailure() {
        result(FlutterError(code: "INIT_FAILED", message: "Virtual display unavailable", details: failure))
      } else {
        result(true)
      }
    case "createDisplay":
      let args = call.arguments as? [String: Any]
      let rawConfigs = args?["configs"] as? [[String: Any]]
      let retainModes = args?["retainModes"] as? Bool == true
      macVirtualDisplayQueue.async {
        let defaultConfig = self.macDefaultDisplayConfig()
        let primaryConfig =
          rawConfigs?.compactMap { self.macVirtualDisplayConfig(from: $0) }.first
          ?? defaultConfig
        let configs = self.macCreateDisplayConfigs(
          primary: primaryConfig,
          rawConfigs: rawConfigs
        )
        let created = self.spawnMacVirtualDisplay(
          width: primaryConfig.width,
          height: primaryConfig.height,
          refreshRate: primaryConfig.refreshRate,
          configs: configs,
          retainModes: retainModes
        )
        DispatchQueue.main.async {
          if let failure = created.failure {
            result(FlutterError(code: "CREATE_FAILED", message: "Failed to create display", details: failure))
          } else {
            result(created.id)
          }
        }
      }
    case "removeDisplay":
      let args = call.arguments as? [String: Any]
      let displayUid = args?["displayUid"] as? Int ?? -1
      macVirtualDisplayQueue.async {
        let ok = self.terminateMacVirtualDisplay(displayUid)
        DispatchQueue.main.async { result(ok) }
      }
    case "getAllDisplays":
      result(macDisplayList().count)
    case "getDisplayList":
      result(macDisplayList())
    case "changeDisplaySettings":
      guard
        let args = call.arguments as? [String: Any],
        let displayUid = args["displayUid"] as? Int,
        let width = args["width"] as? Int,
        let height = args["height"] as? Int,
        let refreshRate = args["refreshRate"] as? Int
      else {
        result(false)
        return
      }
      macVirtualDisplayQueue.async {
        let ok = self.setMacDisplayMode(
          displayId: displayUid,
          width: width,
          height: height,
          refreshRate: refreshRate
        )
        DispatchQueue.main.async { result(ok) }
      }
    case "getDisplayConfigs":
      let args = call.arguments as? [String: Any]
      let displayUid = args?["displayUid"] as? Int ?? Int(CGMainDisplayID())
      result(macDisplayConfigs(CGDirectDisplayID(displayUid)))
    case "getCustomDisplayConfigs":
      result(macCustomDisplayConfigs())
    case "setCustomDisplayConfigs":
      let args = call.arguments as? [String: Any]
      let configs = args?["configs"] as? [[String: Any]] ?? []
      result(setMacCustomDisplayConfigs(configs))
    case "setDisplayOrientation":
      result(false)
    case "getDisplayOrientation":
      result(0)
    case "setPrimaryDisplay":
      let args = call.arguments as? [String: Any]
      let displayUid = args?["displayIndex"] as? Int ?? -1
      macVirtualDisplayQueue.async {
        let ok = self.setMacPrimaryDisplay(displayUid)
        DispatchQueue.main.async { result(ok) }
      }
    case "setMultiDisplayMode":
      let args = call.arguments as? [String: Any]
      let mode = args?["mode"] as? Int ?? 4
      let primaryDisplayId = args?["primaryDisplayId"] as? Int ?? 0
      macVirtualDisplayQueue.async {
        let ok: Bool
        switch mode {
        case 0:
          ok = self.setMacExtendMode()
        case 1:
          ok = primaryDisplayId > 0
            ? self.setMacPrimaryDisplayOnly(primaryDisplayId)
            : self.setMacSingleDisplayMode(at: 0)
        case 2:
          ok = primaryDisplayId > 0
            ? self.setMacPrimaryDisplayOnly(primaryDisplayId)
            : self.setMacSingleDisplayMode(at: 1)
        case 3:
          ok = self.setMacDuplicateMode()
        default:
          ok = false
        }
        DispatchQueue.main.async { result(ok) }
      }
    case "getCurrentMultiDisplayMode":
      result(getCurrentMacMultiDisplayMode())
    case "setPrimaryDisplayOnly":
      let args = call.arguments as? [String: Any]
      let displayUid = args?["displayUid"] as? Int ?? -1
      macVirtualDisplayQueue.async {
        let ok = self.setMacPrimaryDisplayOnly(displayUid)
        DispatchQueue.main.async { result(ok) }
      }
    case "restoreDisplayConfiguration":
      macVirtualDisplayQueue.async {
        let ok = self.restoreMacDisplayConfiguration()
        DispatchQueue.main.async { result(ok) }
      }
    case "hasPendingConfiguration":
      macVirtualDisplayQueue.async {
        let hasPending = self.macDisplayConfigurationBackup != nil
        DispatchQueue.main.async { result(hasPending) }
      }
    case "getLastDisplayError":
      macVirtualDisplayQueue.async {
        let message = self.macLastVirtualDisplayError
        DispatchQueue.main.async { result(message) }
      }
    case "updateStaticMonitors":
      result(nil)
#else
    case "initParsecVdd":
      result(false)
    case "createDisplay":
      result(-1)
    case "removeDisplay":
      result(false)
    case "getAllDisplays":
      result(basicMacDisplayList().count)
    case "getDisplayList":
      result(basicMacDisplayList())
    case "changeDisplaySettings":
      result(false)
    case "getDisplayConfigs":
      result([])
    case "getCustomDisplayConfigs":
      result([])
    case "setCustomDisplayConfigs":
      result(false)
    case "setDisplayOrientation":
      result(false)
    case "getDisplayOrientation":
      result(0)
    case "setPrimaryDisplay":
      result(false)
    case "setMultiDisplayMode":
      result(false)
    case "getCurrentMultiDisplayMode":
      result(4)
    case "setPrimaryDisplayOnly":
      result(false)
    case "restoreDisplayConfiguration":
      result(false)
    case "hasPendingConfiguration":
      result(false)
    case "getLastDisplayError":
      result(nil)
    case "updateStaticMonitors":
      result(nil)
#endif
    default: result(FlutterMethodNotImplemented)
    }
  }
}
