import Cocoa
import FlutterMacOS

final class ScrollInjector {
  private let inputSession: MacInputSession
  init(session: MacInputSession) { inputSession = session }

#if DEBUG
  var postForTesting: ((CGEvent) -> Void)?
#endif
  private func post(_ event: CGEvent) {
#if DEBUG
    if let postForTesting { postForTesting(event); return }
#endif
    event.post(tap: .cghidEventTap)
  }

  private func nativeWheelDelta(_ logicalDelta: Double) -> Int32? {
      guard logicalDelta.isFinite else { return nil }
      let rounded = (-logicalDelta).rounded()
      let clamped = min(
          max(rounded, Double(Int32.min)),
          Double(Int32.max)
      )
      return Int32(clamped)
  }

  func performMouseScroll(dx: Double, dy: Double) {
      let eventSource = CGEventSource(stateID: inputSession.mouseState)

      guard
          let verticalWheel = nativeWheelDelta(dy),
          let horizontalWheel = nativeWheelDelta(dx)
      else {
          return
      }

      if horizontalWheel != 0 || verticalWheel != 0 {
          let wheelCount: UInt32 = horizontalWheel != 0 ? 2 : 1
          // RD_MOUSE_SCROLL uses logical page direction (+x right, +y down).
          // CoreGraphics wheel1/wheel2 use physical direction (+up/+left).
          if let scrollEvent = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: wheelCount, wheel1: verticalWheel, wheel2: horizontalWheel, wheel3: 0) {
              post(scrollEvent)
          }
      }
  }

  static func nativeTrackpadPointDelta(_ logicalDelta: Double) -> Int32? {
      guard logicalDelta.isFinite else { return nil }
      if logicalDelta == 0 { return 0 }

      // CoreGraphics wheel/point axes use the opposite sign from our logical
      // page direction. Preserve their 1:1 magnitude for whole pixels; only
      // clamp a non-zero subpixel delta to the smallest representable integer.
      var rounded = (-logicalDelta).rounded()
      if rounded == 0 {
          rounded = logicalDelta.isLess(than: 0) ? 1 : -1
      }
      let clamped = min(
          max(rounded, Double(Int32.min)),
          Double(Int32.max)
      )
      return Int32(clamped)
  }

  private func nativeTrackpadScrollPhase(_ phase: String) -> Int64 {
      switch phase {
      case "mayBegin":
          return Int64(CGScrollPhase.mayBegin.rawValue)
      case "began":
          return Int64(CGScrollPhase.began.rawValue)
      case "changed", "stationary":
          return Int64(CGScrollPhase.changed.rawValue)
      case "ended":
          return Int64(CGScrollPhase.ended.rawValue)
      case "cancelled":
          return Int64(CGScrollPhase.cancelled.rawValue)
      default:
          return 0
      }
  }

  private func nativeTrackpadMomentumPhase(_ phase: String) -> Int64 {
      switch phase {
      case "mayBegin", "began":
          return Int64(CGMomentumScrollPhase.begin.rawValue)
      case "changed", "stationary":
          return Int64(CGMomentumScrollPhase.continuous.rawValue)
      case "ended", "cancelled":
          return Int64(CGMomentumScrollPhase.end.rawValue)
      default:
          return Int64(CGMomentumScrollPhase.none.rawValue)
      }
  }

  func performTrackpadScroll(
      dx: Double,
      dy: Double,
      phase: String,
      isMomentum: Bool
  ) {
      guard
          let horizontalPoint = Self.nativeTrackpadPointDelta(dx),
          let verticalPoint = Self.nativeTrackpadPointDelta(dy)
      else {
          return
      }

      let eventSource = CGEventSource(stateID: inputSession.mouseState)
      let wheelCount: UInt32 = horizontalPoint != 0 ? 2 : 1
      guard let scrollEvent = CGEvent(
          scrollWheelEvent2Source: eventSource,
          units: .pixel,
          wheelCount: wheelCount,
          wheel1: verticalPoint,
          wheel2: horizontalPoint,
          wheel3: 0
      ) else {
          return
      }

      // RD trackpad deltas use logical page direction. CoreGraphics fields use
      // the opposite gesture/device direction. Fixed-point preserves the exact
      // fraction; point/wheel fields provide the closest non-zero integer.
      scrollEvent.setDoubleValueField(
          .scrollWheelEventFixedPtDeltaAxis1,
          value: -dy
      )
      scrollEvent.setDoubleValueField(
          .scrollWheelEventFixedPtDeltaAxis2,
          value: -dx
      )
      scrollEvent.setIntegerValueField(
          .scrollWheelEventPointDeltaAxis1,
          value: Int64(verticalPoint)
      )
      scrollEvent.setIntegerValueField(
          .scrollWheelEventPointDeltaAxis2,
          value: Int64(horizontalPoint)
      )
      scrollEvent.setIntegerValueField(
          .scrollWheelEventIsContinuous,
          value: 1
      )
      scrollEvent.setIntegerValueField(
          .scrollWheelEventScrollPhase,
          value: isMomentum ? 0 : nativeTrackpadScrollPhase(phase)
      )
      scrollEvent.setIntegerValueField(
          .scrollWheelEventMomentumPhase,
          value: isMomentum ? nativeTrackpadMomentumPhase(phase) : 0
      )
      post(scrollEvent)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "mouseScroll":
      if let args = call.arguments as? [String: Any],
        let dx = args["dx"] as? Double,
        let dy = args["dy"] as? Double {
        // 调用鼠标移动函数
        performMouseScroll(dx: dx, dy: dy)
        result(nil) // 表示成功执行，不返回值
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for Mouse Scroll", details: nil))
      }
    case "trackpadScroll":
      if let args = call.arguments as? [String: Any],
        let dx = args["dx"] as? Double,
        let dy = args["dy"] as? Double,
        let phase = args["phase"] as? String,
        let isMomentum = args["isMomentum"] as? Bool {
        performTrackpadScroll(
          dx: dx,
          dy: dy,
          phase: phase,
          isMomentum: isMomentum
        )
        result(nil)
      } else {
        result(FlutterError(code: "BAD_ARGS", message: "Missing or incorrect arguments for Trackpad Scroll", details: nil))
      }
    default: result(FlutterMethodNotImplemented)
    }
  }
}
