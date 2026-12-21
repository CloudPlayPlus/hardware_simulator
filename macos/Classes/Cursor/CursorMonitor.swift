import Cocoa
import FlutterMacOS

class CursorConstants {
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  static let cursorInvisible = 1
#endif
  static let cursorVisible = 2
  static let cursorUpdatedDefault = 3
  static let cursorUpdatedImage = 4
  static let cursorUpdatedCached = 5
  static let cursorPositionChanged = 6
}

final class CursorMonitor {
  private let inputSession: MacInputSession
  private let displays: VirtualDisplayManager
  private let mouse: MouseInjector
  weak var methodChannel: FlutterMethodChannel?

  init(session: MacInputSession, displays: VirtualDisplayManager, mouse: MouseInjector) {
    inputSession = session
    self.displays = displays
    self.mouse = mouse
  }

  deinit {
    if locked { unlock() }
    stopTrackingMouse()
    if let mouseMovedMonitor { NSEvent.removeMonitor(mouseMovedMonitor) }
    if let cursorPositionMonitor { NSEvent.removeMonitor(cursorPositionMonitor) }
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    stopCursorVisibilityTimer()
    if let cursorVisibilityProcessHandle {
      dlclose(cursorVisibilityProcessHandle)
    }
#endif
  }

#if DEBUG
  var setSystemLockForTesting: ((Bool) -> Void)?
  var localMonitorForTesting: AnyObject? { monitor as AnyObject? }
  var cursorSeedRefreshHandlerForTesting: (() -> Void)?
  var cursorSeedProducerActiveForTesting: Bool {
    cursorSeedProducerActive
  }
#endif
  var defaultCursorHasher: CursorHasher?
  var cursorSeedProducerActive = false
  private func cursorLocationInQuartzCoordinates(
      windowXPercent: Double,
      windowYPercent: Double
  ) -> CGPoint? {
      guard let mainWindow = NSApplication.shared.mainWindow ??
              NSApplication.shared.windows.first,
            let contentView = mainWindow.contentView,
            let mainScreen = NSScreen.screens.first else {
          return nil
      }

      let bounds = contentView.bounds
      let localPoint = CGPoint(
          x: bounds.minX + min(max(windowXPercent, 0.0), 1.0) * bounds.width,
          y: bounds.maxY - min(max(windowYPercent, 0.0), 1.0) * bounds.height
      )
      let windowPoint = contentView.convert(localPoint, to: nil)
      let appKitScreenPoint = mainWindow.convertPoint(toScreen: windowPoint)

      // AppKit's global Y axis points up from the main display's bottom-left;
      // Quartz cursor coordinates point down from its top-left.
      return CGPoint(
          x: appKitScreenPoint.x,
          y: mainScreen.frame.maxY - appKitScreenPoint.y
      )
  }

  private var locked = false

  private func setSystemLock(_ enabled: Bool) {
#if DEBUG
    if let override = setSystemLockForTesting {
      override(enabled)
      return
    }
#endif
    CGAssociateMouseAndMouseCursorPosition(enabled ? 0 : 1)
    if enabled { NSCursor.hide() } else { NSCursor.unhide() }
  }

  private func unlock() {
    guard locked else { return }
    setSystemLock(false)
    locked = false
  }

  private var monitor: Any?

  // 监听鼠标移动并解耦鼠标和光标
  func startTrackingMouse() {
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] event -> NSEvent? in
          self?.handleMouseMove(event)
          return event
      }
  }

  // 停止监听
  func stopTrackingMouse() {
      if let monitor = monitor {
          NSEvent.removeMonitor(monitor)
          self.monitor = nil
      }
  }

  // 处理鼠标移动事件
  private func handleMouseMove(_ event: NSEvent) {
      let deltaX = event.deltaX
      let deltaY = event.deltaY

      methodChannel?.invokeMethod("onCursorMoved", arguments: [
          "dx": deltaX,
          "dy": deltaY,
      ])
  }

  var mouseMovedMonitor: Any?
  var cursorPositionMonitor: Any?
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  var cursorVisibilityTimer: DispatchSourceTimer?
  var lastCursorVisible: Bool?
  var lastWindowServerCursorVisible: Bool?
  var previousCursorVisibilityImageHash: String?
  // 远程注入移动后 WindowServer getter 可能一直停留在 false；新的非透明纹理
  // 证明系统已经重新绘制光标，不能被同一个滞留值立即覆盖。
  var cursorTextureProvesVisible = false
#endif
  struct CursorImageSignature: Hashable {
    let imageHash: String
    let pixelWidth: UInt32
    let pixelHeight: UInt32
    let hotSpotX: UInt32
    let hotSpotY: UInt32
    let systemCursorId: Int?
    let sourceDevicePixelRatioBits: UInt32
  }

  static func cursorImageSignature(
    image: NSImage,
    imageHash: String,
    hotSpot: NSPoint,
    systemCursorId: Int?
  ) -> CursorImageSignature {
    let bitmapRep = image.representations.first(where: {
      $0 is NSBitmapImageRep
    }) as? NSBitmapImageRep
    let pixelWidth = bitmapRep?.pixelsWide ?? 0
    let pixelHeight = bitmapRep?.pixelsHigh ?? 0
    let pointSize = image.size.width > 0 && image.size.height > 0
      ? image.size
      : bitmapRep?.size ?? .zero
    let hotSpotPixels = cursorHotSpotInPixels(
      hotSpot,
      pixelWidth: pixelWidth,
      pixelHeight: pixelHeight,
      pointSize: pointSize
    )
    let sourceDevicePixelRatio = cursorDevicePixelRatio(
      pixelWidth: pixelWidth,
      pixelHeight: pixelHeight,
      pointSize: pointSize
    )

    return CursorImageSignature(
      imageHash: imageHash,
      pixelWidth: UInt32(clamping: pixelWidth),
      pixelHeight: UInt32(clamping: pixelHeight),
      hotSpotX: hotSpotPixels.x,
      hotSpotY: hotSpotPixels.y,
      systemCursorId: systemCursorId,
      sourceDevicePixelRatioBits: sourceDevicePixelRatio.bitPattern
    )
  }

  static func cursorBitmapChangedForVisibility(
    previousImageHash: String?,
    currentImageHash: String
  ) -> Bool {
    previousImageHash != currentImageHash
  }

  var previousCursorImageSignature: CursorImageSignature?
  var cursorChangedCallbacks = Set<Int>()
  var cursorPositionCallbacks = Set<Int>()
  var cursorHashByImageSignature = Dictionary<CursorImageSignature, UInt32>()
  var cursorHashesByCallback = Dictionary<Int, Set<UInt32>>()
  var hookAllCursorImage = Dictionary<Int, Bool>()
  let cursorMonitorMask: NSEvent.EventTypeMask = [
    .mouseMoved,
    .leftMouseDragged,
    .rightMouseDragged,
    .otherMouseDragged,
    .leftMouseDown,
    .leftMouseUp,
    .rightMouseDown,
    .rightMouseUp,
    .otherMouseDown,
    .otherMouseUp,
  ]
  static let cursorTransitionProbeDelaysMs = [16, 50]

  static func shouldScheduleCursorTransitionProbes(
    isDmgDistribution: Bool,
    cursorSeedProducerActive: Bool
  ) -> Bool {
    !isDmgDistribution || !cursorSeedProducerActive
  }

  private var cursorTransitionProbesEnabled: Bool {
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    let isDmgDistribution = true
#else
    let isDmgDistribution = false
#endif
    return Self.shouldScheduleCursorTransitionProbes(
      isDmgDistribution: isDmgDistribution,
      cursorSeedProducerActive: cursorSeedProducerActive
    )
  }
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  static let cursorVisibilityPollIntervalMs = 200

  private typealias CGCursorIsVisibleFunction = @convention(c) () -> Int32
  private var cgCursorIsVisibleFunction: CGCursorIsVisibleFunction?
  private var cgCursorIsVisibleLookupAttempted = false
  private var cursorVisibilityProcessHandle: UnsafeMutableRawPointer?

  private typealias SLCursorIsVisibleFunction = @convention(c) () -> Int32
  private var slCursorIsVisibleFunction: SLCursorIsVisibleFunction?
  private var slCursorIsVisibleLookupAttempted = false
#endif

  func JSHash(buffer: [UInt8], size: Int) -> UInt32 {
    var hash: UInt32 = 1315423911
    for i in 0..<size {
        hash ^= ((hash << 5) &+ UInt32(buffer[i]) &+ (hash >> 2))
    }
    return hash & 0x7FFFFFFF
  }

  static func cursorHotSpotInPixels(
    _ hotSpot: NSPoint,
    pixelWidth: Int,
    pixelHeight: Int,
    pointSize: NSSize
  ) -> (x: UInt32, y: UInt32) {
    let scaleX = pointSize.width > 0
      ? CGFloat(pixelWidth) / pointSize.width
      : 1
    let scaleY = pointSize.height > 0
      ? CGFloat(pixelHeight) / pointSize.height
      : 1

    return (
      x: cursorCoordinate(hotSpot.x * scaleX),
      y: cursorCoordinate(hotSpot.y * scaleY)
    )
  }

  static func cursorDevicePixelRatio(
    pixelWidth: Int,
    pixelHeight: Int,
    pointSize: NSSize
  ) -> Float32 {
    let scaleX = pointSize.width > 0
      ? CGFloat(pixelWidth) / pointSize.width
      : 1
    let scaleY = pointSize.height > 0
      ? CGFloat(pixelHeight) / pointSize.height
      : 1
    let average = (scaleX + scaleY) / 2
    guard average.isFinite, average > 0 else { return 1 }
    return Float32(min(max(average, 0.25), 8))
  }

  private static func cursorCoordinate(_ value: CGFloat) -> UInt32 {
    guard value.isFinite, value > 0 else { return 0 }
    return UInt32(min(value.rounded(), CGFloat(UInt32.max)))
  }

  private func appendUInt32BE(_ value: UInt32, to bytes: inout [UInt8]) {
    bytes.append(UInt8((value >> 24) & 0xFF))
    bytes.append(UInt8((value >> 16) & 0xFF))
    bytes.append(UInt8((value >> 8) & 0xFF))
    bytes.append(UInt8(value & 0xFF))
  }

  private func appendUInt32LE(_ value: UInt32, to bytes: inout [UInt8]) {
    bytes.append(UInt8(value & 0xFF))
    bytes.append(UInt8((value >> 8) & 0xFF))
    bytes.append(UInt8((value >> 16) & 0xFF))
    bytes.append(UInt8((value >> 24) & 0xFF))
  }

  func encodeCursorBitmap(
    image: NSImage,
    hotSpot: NSPoint,
    systemCursorId: UInt32 = 0
  ) -> (hash: UInt32, payload: Data)? {
    guard let bitmapRep = image.representations.first(where: {
      $0 is NSBitmapImageRep
    }) as? NSBitmapImageRep,
      let pixels = getBitMapInt8(bitmapRep: bitmapRep) else {
      return nil
    }

    // NSCursor.hotSpot is expressed in the NSImage coordinate space. Prefer
    // the image's logical point size because a raw bitmap rep may report its
    // pixel dimensions as its size, then fall back to the rep if necessary.
    let pointSize = image.size.width > 0 && image.size.height > 0
      ? image.size
      : bitmapRep.size
    let hotSpotPixels = Self.cursorHotSpotInPixels(
      hotSpot,
      pixelWidth: bitmapRep.pixelsWide,
      pixelHeight: bitmapRep.pixelsHigh,
      pointSize: pointSize
    )
    let sourceDevicePixelRatio = Self.cursorDevicePixelRatio(
      pixelWidth: bitmapRep.pixelsWide,
      pixelHeight: bitmapRep.pixelsHigh,
      pointSize: pointSize
    )

    var hashInput: [UInt8] = []
    appendUInt32BE(UInt32(clamping: bitmapRep.pixelsWide), to: &hashInput)
    appendUInt32BE(UInt32(clamping: bitmapRep.pixelsHigh), to: &hashInput)
    appendUInt32BE(hotSpotPixels.x, to: &hashInput)
    appendUInt32BE(hotSpotPixels.y, to: &hashInput)
    appendUInt32LE(systemCursorId, to: &hashInput)
    appendUInt32LE(sourceDevicePixelRatio.bitPattern, to: &hashInput)
    hashInput.append(contentsOf: pixels)
    let messageHash = JSHash(buffer: hashInput, size: hashInput.count)

    var bytes: [UInt8] = [9]
    appendUInt32BE(UInt32(clamping: bitmapRep.pixelsWide), to: &bytes)
    appendUInt32BE(UInt32(clamping: bitmapRep.pixelsHigh), to: &bytes)
    appendUInt32BE(hotSpotPixels.x, to: &bytes)
    appendUInt32BE(hotSpotPixels.y, to: &bytes)
    appendUInt32BE(messageHash, to: &bytes)
    appendUInt32LE(systemCursorId, to: &bytes)
    appendUInt32LE(sourceDevicePixelRatio.bitPattern, to: &bytes)
    bytes.append(contentsOf: pixels)
    return (messageHash, Data(bytes))
  }

  static func cursorImageIsFullyTransparent(_ image: NSImage) -> Bool? {
    var inspectedRepresentation = false
    for case let bitmapRep as NSBitmapImageRep in image.representations {
      guard bitmapRep.pixelsWide > 0, bitmapRep.pixelsHigh > 0 else {
        continue
      }
      guard bitmapRep.hasAlpha else { return false }
      if let transparent = bitmapRepresentationIsFullyTransparent(bitmapRep) {
        inspectedRepresentation = true
        if !transparent { return false }
      }
    }
    return inspectedRepresentation ? true : nil
  }

  static func combinedCursorVisibility(
    windowServerVisible: Bool,
    cursorImageIsFullyTransparent: Bool?
  ) -> Bool {
    return windowServerVisible && cursorImageIsFullyTransparent != true
  }

  static func reconciledCursorVisibility(
    windowServerVisible: Bool,
    previousWindowServerVisible: Bool?,
    cursorTextureProvesVisible: Bool,
    cursorImageIsFullyTransparent: Bool?
  ) -> (visible: Bool, cursorTextureProvesVisible: Bool) {
    if cursorImageIsFullyTransparent == true {
      return (false, false)
    }
    if windowServerVisible {
      return (true, false)
    }
    if previousWindowServerVisible == nil || previousWindowServerVisible == true {
      return (false, false)
    }
    return (cursorTextureProvesVisible, cursorTextureProvesVisible)
  }

  private static func bitmapRepresentationIsFullyTransparent(
    _ bitmapRep: NSBitmapImageRep
  ) -> Bool? {
    if bitmapRep.bitsPerSample == 8,
       !bitmapRep.isPlanar,
       let bitmapData = bitmapRep.bitmapData {
      let bytesPerPixel = bitmapRep.bitsPerPixel / 8
      guard bytesPerPixel > 0 else { return nil }
      let alphaOffset = bitmapRep.bitmapFormat.contains(.alphaFirst)
        ? 0
        : bytesPerPixel - 1

      for y in 0..<bitmapRep.pixelsHigh {
        let row = bitmapData.advanced(by: y * bitmapRep.bytesPerRow)
        for x in 0..<bitmapRep.pixelsWide {
          if row[x * bytesPerPixel + alphaOffset] != 0 {
            return false
          }
        }
      }
      return true
    }

    var inspectedPixel = false
    for y in 0..<bitmapRep.pixelsHigh {
      for x in 0..<bitmapRep.pixelsWide {
        guard let color = bitmapRep.colorAt(x: x, y: y) else { continue }
        inspectedPixel = true
        if color.alphaComponent > 0 { return false }
      }
    }
    return inspectedPixel ? true : nil
  }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  private static func cursorVisibilityValue(_ rawValue: Int32?) -> Bool? {
    return rawValue.map { $0 != 0 }
  }

  private func currentWindowServerCursorVisibility() -> Bool {
    if let slCursorIsVisible = resolveSLCursorIsVisibleFunction() {
      return Self.cursorVisibilityValue(slCursorIsVisible()) ?? true
    } else if let cgCursorIsVisible = resolveCGCursorIsVisibleFunction() {
      return Self.cursorVisibilityValue(cgCursorIsVisible()) ?? true
    }
    return true
  }

  private func currentSystemCursorVisibility() -> Bool {
    let windowServerVisible = currentWindowServerCursorVisibility()
    let cursorImage = NSCursor.currentSystem?.image
    let cursorImageIsFullyTransparent = cursorImage.flatMap {
      Self.cursorImageIsFullyTransparent($0)
    }
    let result = Self.reconciledCursorVisibility(
      windowServerVisible: windowServerVisible,
      previousWindowServerVisible: lastWindowServerCursorVisible,
      cursorTextureProvesVisible: cursorTextureProvesVisible,
      cursorImageIsFullyTransparent: cursorImageIsFullyTransparent
    )
    lastWindowServerCursorVisible = windowServerVisible
    cursorTextureProvesVisible = result.cursorTextureProvesVisible
    return result.visible
  }

  private func updateCursorVisibilityAfterTextureChange(_ image: NSImage) {
    let cursorImageIsFullyTransparent = Self.cursorImageIsFullyTransparent(image)
    guard cursorImageIsFullyTransparent != nil else { return }

    let windowServerVisible = currentWindowServerCursorVisibility()
    let result = Self.reconciledCursorVisibility(
      windowServerVisible: windowServerVisible,
      previousWindowServerVisible: lastWindowServerCursorVisible,
      cursorTextureProvesVisible: cursorImageIsFullyTransparent == false,
      cursorImageIsFullyTransparent: cursorImageIsFullyTransparent
    )
    lastWindowServerCursorVisible = windowServerVisible
    cursorTextureProvesVisible = result.cursorTextureProvesVisible
    updateCursorVisibility(result.visible)
  }

  private func sendCursorInvisible(callbackID: Int) {
    methodChannel?.invokeMethod("onCursorImageMessage", arguments: [
      "callbackID": callbackID,
      "message": CursorConstants.cursorInvisible,
      "msg_info": 0,
      "cursorImage": FlutterStandardTypedData.init(bytes: Data([]))
    ])
  }

  private func sendCursorVisibility(callbackID: Int, visible: Bool) {
    if visible {
      sendCursorImagePosition(callbackID: callbackID)
    } else {
      sendCursorInvisible(callbackID: callbackID)
    }
  }

  private func updateCursorVisibility(_ visible: Bool) {
    guard lastCursorVisible != visible else { return }

    lastCursorVisible = visible
    for callbackID in cursorChangedCallbacks {
      sendCursorVisibility(callbackID: callbackID, visible: visible)
    }
  }

  private func pollCursorVisibility() {
    guard inputSession == .desktop, !cursorChangedCallbacks.isEmpty else { return }

    updateCursorVisibility(currentSystemCursorVisibility())
  }

  private func startCursorVisibilityTimer() {
    guard cursorVisibilityTimer == nil else { return }

    let intervalMs = Self.cursorVisibilityPollIntervalMs
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(
      deadline: .now() + .milliseconds(intervalMs),
      repeating: .milliseconds(intervalMs),
      leeway: .milliseconds(25)
    )
    timer.setEventHandler { [weak self] in
      self?.pollCursorVisibility()
    }
    cursorVisibilityTimer = timer
    timer.resume()
  }

  private func stopCursorVisibilityTimer() {
    cursorVisibilityTimer?.setEventHandler {}
    cursorVisibilityTimer?.cancel()
    cursorVisibilityTimer = nil
    lastCursorVisible = nil
    lastWindowServerCursorVisible = nil
    cursorTextureProvesVisible = false
  }

  func updateCursorVisibilityAfterInjectedMouseMove() {
    pollCursorVisibility()
  }

  private func resolveCGCursorIsVisibleFunction() -> CGCursorIsVisibleFunction? {
    if cgCursorIsVisibleLookupAttempted {
      return cgCursorIsVisibleFunction
    }
    cgCursorIsVisibleLookupAttempted = true

    guard let processHandle = dlopen(nil, RTLD_LAZY) else { return nil }
    guard let symbol = dlsym(processHandle, "CGCursorIsVisible") else {
      dlclose(processHandle)
      return nil
    }
    cursorVisibilityProcessHandle = processHandle
    cgCursorIsVisibleFunction = unsafeBitCast(
      symbol,
      to: CGCursorIsVisibleFunction.self
    )
    return cgCursorIsVisibleFunction
  }

  private func resolveSLCursorIsVisibleFunction() -> SLCursorIsVisibleFunction? {
    if slCursorIsVisibleLookupAttempted {
      return slCursorIsVisibleFunction
    }
    slCursorIsVisibleLookupAttempted = true

    if let skyLight = displays.loadMacSkyLight(),
       let symbol = dlsym(skyLight, "SLCursorIsVisible") {
      slCursorIsVisibleFunction = unsafeBitCast(
        symbol,
        to: SLCursorIsVisibleFunction.self
      )
    }
    return slCursorIsVisibleFunction
  }
#endif

  private func handleCursorMonitorEvent(_ event: NSEvent) {
    checkMouseCursor()
    sendCursorPositionToAll()

    switch event.type {
    case .leftMouseDown, .leftMouseUp,
         .rightMouseDown, .rightMouseUp,
         .otherMouseDown, .otherMouseUp:
      guard cursorTransitionProbesEnabled else { break }
      // Games commonly swap their cursor after handling the button event or
      // on the following render frame. Bounded follow-up probes catch that
      // transition without introducing a permanent high-frequency timer.
      // One-frame and short-hitch probes cover the common transition window.
      // Changes after 50 ms are picked up by the next mouse event.
      for delay in Self.cursorTransitionProbeDelaysMs {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
          [weak self] in
          self?.checkMouseCursor()
        }
      }
    default:
      break
    }
  }

  func handleScreenCaptureCursorSeedChanged() {
    guard !cursorChangedCallbacks.isEmpty else { return }
#if DEBUG
    if let cursorSeedRefreshHandlerForTesting {
      cursorSeedRefreshHandlerForTesting()
      return
    }
#endif
    checkMouseCursor()
  }

  func getBitMapInt8(bitmapRep: NSBitmapImageRep) -> [UInt8]?{
    let width = bitmapRep.pixelsWide
    let height = bitmapRep.pixelsHigh
    let samplesPerPixel = bitmapRep.samplesPerPixel

    guard let bitmapData = bitmapRep.bitmapData else {
        print("No bitmap Data")
        return nil
    }

    var pixels: [UInt8] = Array(repeating: 0, count: width * height*4)
    for pixelIndex in 0..<width*height{
          pixels[pixelIndex*4+1]  = bitmapData[pixelIndex*samplesPerPixel + 2]
          pixels[pixelIndex*4+2] = bitmapData[pixelIndex*samplesPerPixel + 1]
          pixels[pixelIndex*4+3] =  bitmapData[pixelIndex*samplesPerPixel ]
          pixels[pixelIndex*4+0] = samplesPerPixel == 4 ? bitmapData[pixelIndex*4 + 3] : 255
    }

    return pixels
  }

  private func currentMousePosition() -> (screenId: Int, xPercent: Double, yPercent: Double)? {
    guard let location = mouse.currentMouseLocation() else {
      return nil
    }
    let topology = displays.displayTopologySnapshot()
    for displayId in topology.cursorOrder {
      guard let bounds = topology.bounds[displayId] else {
        continue
      }
      if location.x >= bounds.minX && location.x < bounds.maxX &&
          location.y >= bounds.minY && location.y < bounds.maxY {
        guard let position = MacDisplayCoordinateMapper.normalizedPoint(
          location,
          in: bounds
        ) else {
          continue
        }
        return (
          screenId: displayId,
          xPercent: position.x,
          yPercent: position.y
        )
      }
    }

    let mainDisplayId = CGMainDisplayID()
    let bounds = CGDisplayBounds(mainDisplayId)
    guard !bounds.isNull && !bounds.isEmpty else {
      return nil
    }
    guard let position = MacDisplayCoordinateMapper.normalizedPoint(
      location,
      in: bounds
    ) else {
      return nil
    }
    return (
      screenId: Int(mainDisplayId),
      xPercent: position.x,
      yPercent: position.y
    )
  }

  private func sendCursorPosition(callbackID: Int, message: Int = CursorConstants.cursorPositionChanged) {
    guard let position = currentMousePosition() else {
      return
    }
    methodChannel?.invokeMethod("onCursorPositionMessage", arguments: [
      "callbackID": callbackID,
      "message": message,
      "screenId": position.screenId,
      "xPercent": position.xPercent,
      "yPercent": position.yPercent,
    ])
  }

  private func sendCursorImagePosition(callbackID: Int, message: Int = CursorConstants.cursorVisible) {
    guard let position = currentMousePosition() else {
      return
    }
    let positionBytes = cursorPositionPayload(position.xPercent, position.yPercent)

    methodChannel?.invokeMethod("onCursorImageMessage", arguments: [
      "callbackID": callbackID,
      "message": message,
      "msg_info": position.screenId,
      "cursorImage": FlutterStandardTypedData.init(bytes: positionBytes)
    ])
  }

  private func cursorPositionPayload(_ xPercent: Double, _ yPercent: Double) -> Data {
    var bytes = Data()
    appendUInt16LE(encodeUnitU16(xPercent), to: &bytes)
    appendUInt16LE(encodeUnitU16(yPercent), to: &bytes)
    return bytes
  }

  private func encodeUnitU16(_ value: Double) -> UInt16 {
    if !value.isFinite || value <= 0.0 {
      return 0
    }
    if value >= 1.0 {
      return UInt16.max
    }
    return UInt16((value * 65535.0).rounded())
  }

  private func appendUInt16LE(_ value: UInt16, to data: inout Data) {
    var littleEndian = value.littleEndian
    withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
  }

  private func sendCursorPositionToAll(message: Int = CursorConstants.cursorPositionChanged) {
    for callbackID in cursorPositionCallbacks {
      sendCursorPosition(callbackID: callbackID, message: message)
    }
  }

  private func callbackHasCursorHash(_ callbackID: Int, _ hash: UInt32) -> Bool {
    return cursorHashesByCallback[callbackID]?.contains(hash) ?? false
  }

  private func markCursorHashSeen(_ callbackID: Int, _ hash: UInt32) {
    var hashes = cursorHashesByCallback[callbackID] ?? Set<UInt32>()
    hashes.insert(hash)
    cursorHashesByCallback[callbackID] = hashes
  }

  private func checkMouseCursor() {
    guard !cursorChangedCallbacks.isEmpty,
      let currentCursor = NSCursor.currentSystem else {
      return
    }

    let cursorImage = currentCursor.image
    let hotSpot = currentCursor.hotSpot
    let cursorImageHashes = sha256ForAllBitmapReps(in: cursorImage)
    let systemCursorId = defaultCursorHasher?.systemCursorId(for: currentCursor)
    let cursorImageSignature = Self.cursorImageSignature(
      image: cursorImage,
      imageHash: cursorImageHashes,
      hotSpot: hotSpot,
      systemCursorId: systemCursorId
    )

    if cursorImageSignature == previousCursorImageSignature {
        return;
    }
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    if inputSession == .desktop && Self.cursorBitmapChangedForVisibility(
      previousImageHash: previousCursorVisibilityImageHash,
      currentImageHash: cursorImageHashes
    ) {
      updateCursorVisibilityAfterTextureChange(cursorImage)
      previousCursorVisibilityImageHash = cursorImageHashes
    }
#endif
    //system default
    if let cursorIndex = systemCursorId {
        var updatedAllCallbacks = true
        for callbackID in cursorChangedCallbacks {
            if !(hookAllCursorImage[callbackID] ?? false) {
                let message: [String: Any] = [
                    "callbackID": callbackID,
                    "message": CursorConstants.cursorUpdatedDefault,
                    "msg_info": cursorIndex,
                    "cursorImage": FlutterStandardTypedData.init(bytes: Data([]))
                ]
                methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
            } else {
                // For hookAll=true, treat it as if it's not a default cursor
                guard let encoded = encodeCursorBitmap(
                  image: cursorImage,
                  hotSpot: hotSpot,
                  systemCursorId: UInt32(clamping: cursorIndex)
                ) else {
                  updatedAllCallbacks = false
                  continue
                }
                let messageHash = encoded.hash
                cursorHashByImageSignature[cursorImageSignature] = messageHash

                let message: [String: Any] = [
                    "callbackID": callbackID,
                    "message": CursorConstants.cursorUpdatedImage,
                    "msg_info": messageHash,
                    "cursorImage": FlutterStandardTypedData.init(bytes: encoded.payload)
                ]
                methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
                markCursorHashSeen(callbackID, messageHash)
            }
        }
        if updatedAllCallbacks {
          previousCursorImageSignature = cursorImageSignature
        }
        return ;
    }

    //cache iamge
    if let messageHash = cursorHashByImageSignature[cursorImageSignature] {
      var fullImageMessage: [String: Any]? = nil
      if cursorChangedCallbacks.contains(where: { !callbackHasCursorHash($0, messageHash) }) {
        guard let encoded = encodeCursorBitmap(
          image: cursorImage,
          hotSpot: hotSpot
        ) else {
          return
        }
        fullImageMessage = [
          "message": CursorConstants.cursorUpdatedImage,
          "msg_info": messageHash,
          "cursorImage": FlutterStandardTypedData.init(bytes: encoded.payload)
        ]
      }
      for callbackID in cursorChangedCallbacks {
        if callbackHasCursorHash(callbackID, messageHash) {
          let message: [String: Any] = [
              "callbackID": callbackID,
              "message": CursorConstants.cursorUpdatedCached,
              "msg_info": messageHash,
              "cursorImage": FlutterStandardTypedData.init(bytes: Data([]))
          ]
          methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
        } else if var message = fullImageMessage {
          message["callbackID"] = callbackID
          methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
          markCursorHashSeen(callbackID, messageHash)
        }
      }
      previousCursorImageSignature = cursorImageSignature
      return ;
    }

    guard let encoded = encodeCursorBitmap(
      image: cursorImage,
      hotSpot: hotSpot
    ) else {
      return
    }
    let messageHash = encoded.hash
    cursorHashByImageSignature[cursorImageSignature] = messageHash

    for callbackID in cursorChangedCallbacks {
      let message: [String: Any] = [
          "callbackID": callbackID,
          "message": CursorConstants.cursorUpdatedImage,
          "msg_info": messageHash,
          "cursorImage": FlutterStandardTypedData.init(bytes: encoded.payload)
      ]
      methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
      markCursorHashSeen(callbackID, messageHash)
    }
    previousCursorImageSignature = cursorImageSignature
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "lockCursor":
      guard !locked else { result(nil); return }
      locked = true
      setSystemLock(true)
      startTrackingMouse()
      result(nil)
    case "unlockCursor":
      unlock()
      stopTrackingMouse()
      result(nil)
    case "unlockCursorAndReseed":
      guard let args = call.arguments as? [String: Any],
            let windowXPercent = args["x"] as? Double,
            let windowYPercent = args["y"] as? Double else {
        result(FlutterError(
          code: "BAD_ARGS",
          message: "Missing cursor re-seed position",
          details: nil
        ))
        return
      }

      stopTrackingMouse()
      if let location = cursorLocationInQuartzCoordinates(
          windowXPercent: windowXPercent,
          windowYPercent: windowYPercent
      ) {
        // CGWarpMouseCursorPosition changes the physical cursor location
        // without posting a mouse event, so the move cannot echo remotely.
        CGWarpMouseCursorPosition(location)
      }
      unlock()
      result(nil)
    case "hookCursorImage":
      if let args = call.arguments as? [String: Any],
          let callbackID = args["callbackID"] as? Int,
          let hookAll = args["hookAll"] as? Bool {
          if cursorChangedCallbacks.count == 0 {
            mouseMovedMonitor = NSEvent.addGlobalMonitorForEvents(matching: cursorMonitorMask) { [weak self] event in
              self?.handleCursorMonitorEvent(event)
            }
            if let monitor = cursorPositionMonitor {
              NSEvent.removeMonitor(monitor)
              cursorPositionMonitor = nil
            }
          }
          cursorChangedCallbacks.insert(callbackID)
          hookAllCursorImage[callbackID] = hookAll

          // Seed every callback with the current texture. Collaborative
          // sessions cache it on the Host until that Viewer clicks or drags.
          if let currentCursor = NSCursor.currentSystem {
              let cursorImage = currentCursor.image
              let cursorImageHashes = sha256ForAllBitmapReps(in: cursorImage)
              let systemCursorId =
                defaultCursorHasher?.systemCursorId(for: currentCursor)
              let cursorImageSignature = Self.cursorImageSignature(
                image: cursorImage,
                imageHash: cursorImageHashes,
                hotSpot: currentCursor.hotSpot,
                systemCursorId: systemCursorId
              )
              if !hookAll, let cursorIndex = systemCursorId {
                  let message: [String: Any] = [
                      "callbackID": callbackID,
                      "message": CursorConstants.cursorUpdatedDefault,
                      "msg_info": cursorIndex,
                      "cursorImage": FlutterStandardTypedData.init(bytes: Data([]))
                  ]
                  methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
              } else if let encoded = encodeCursorBitmap(
                image: cursorImage,
                hotSpot: currentCursor.hotSpot,
                systemCursorId: UInt32(clamping: systemCursorId ?? 0)
              ) {
                  let messageHash = encoded.hash
                  cursorHashByImageSignature[cursorImageSignature] = messageHash

                  let message: [String: Any] = [
                      "callbackID": callbackID,
                      "message": CursorConstants.cursorUpdatedImage,
                      "msg_info": messageHash,
                      "cursorImage": FlutterStandardTypedData.init(bytes: encoded.payload)
                  ]
                  methodChannel?.invokeMethod("onCursorImageMessage", arguments: message)
                  markCursorHashSeen(callbackID, messageHash)
#if !CLOUDPLAYPLUS_DMG_DISTRIBUTION
                  sendCursorImagePosition(callbackID: callbackID)
#endif
              }
          }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
          // The viewer owns position and visibility at LoginWindow. Keep shape updates.
          if inputSession == .desktop {
            let visible = currentSystemCursorVisibility()
            if lastCursorVisible == visible {
              sendCursorVisibility(callbackID: callbackID, visible: visible)
            } else {
              updateCursorVisibility(visible)
            }
            startCursorVisibilityTimer()
          }
#endif
          result(nil)
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for hookCursorImage", details: nil))
      }
    case "unhookCursorImage":
      if let args = call.arguments as? [String: Any],
        let callbackID = args["callbackID"] as? Int{
          cursorChangedCallbacks.remove(callbackID)
          hookAllCursorImage.removeValue(forKey: callbackID)
          cursorHashesByCallback.removeValue(forKey: callbackID)
          if cursorChangedCallbacks.count == 0{
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
              stopCursorVisibilityTimer()
#endif
              if let monitor = mouseMovedMonitor {
               NSEvent.removeMonitor(monitor)
               mouseMovedMonitor = nil
            }
            if cursorPositionCallbacks.count > 0 && cursorPositionMonitor == nil {
              cursorPositionMonitor = NSEvent.addGlobalMonitorForEvents(matching: cursorMonitorMask) { [weak self] event in
                self?.sendCursorPositionToAll()
              }
            }
          }
          result(nil)
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for unhookCursorImage", details: nil))
      }
    case "hookCursorPosition":
      guard inputSession == .desktop else { result(nil); return }
      if let args = call.arguments as? [String: Any],
          let callbackID = args["callbackID"] as? Int {
          cursorPositionCallbacks.insert(callbackID)
          if cursorPositionMonitor == nil && mouseMovedMonitor == nil {
            cursorPositionMonitor = NSEvent.addGlobalMonitorForEvents(matching: cursorMonitorMask) { [weak self] event in
              self?.sendCursorPositionToAll()
            }
          }
          sendCursorPosition(callbackID: callbackID)
          result(nil)
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for hookCursorPosition", details: nil))
      }
    case "unhookCursorPosition":
      if let args = call.arguments as? [String: Any],
          let callbackID = args["callbackID"] as? Int {
          cursorPositionCallbacks.remove(callbackID)
          if cursorPositionCallbacks.count == 0, let monitor = cursorPositionMonitor {
            NSEvent.removeMonitor(monitor)
            cursorPositionMonitor = nil
          }
          result(nil)
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for unhookCursorPosition", details: nil))
      }

    default: result(FlutterMethodNotImplemented)
    }
  }
}
