import Cocoa
import FlutterMacOS
import CoreGraphics
import ApplicationServices

struct MacOSTextInputTraits {
  let role: String?
  let subrole: String?
  let enabled: Bool
  let editable: Bool?
  let valueSettable: Bool
}

struct MacOSTextInputDecision: Equatable {
  let active: Bool
  let secure: Bool?
}

final class MacTextInput {
  weak var methodChannel: FlutterMethodChannel?
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  private let macTextInputQueue = DispatchQueue(
    label: "com.cloudplayplus.hardware-simulator.text-input"
  )
  private var macTextInputObserver: AXObserver?
  private var macTextInputObservedApplication: AXUIElement?
  private var macTextInputWorkspaceObserver: NSObjectProtocol?
  private var macTextInputCaptureStarted = false
  private var captureEpoch: UInt64 = 0
  private var macTextInputSnapshot = MacOSTextInputDecision(
    active: false,
    secure: nil
  )
  private var macTextInputSnapshotKnown = false
  private var macTextInputRequestSequence: UInt64 = 0
#endif

  func shutdown() {
    methodChannel = nil
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
    stopMacOSTextInputDecisionCapture(resetSnapshot: false)
#endif
  }

  // MARK: - macOS editable-focus observation and committed text

  static let macTextInputNotificationNames = [
    kAXFocusedUIElementChangedNotification as String
  ]

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  private static let macTextInputObserverCallback: AXObserverCallback = {
    _, element, notification, refcon in
    guard
      notification as String == kAXFocusedUIElementChangedNotification as String,
      let refcon
    else {
      return
    }
    let plugin = Unmanaged<MacTextInput>
      .fromOpaque(refcon)
      .takeUnretainedValue()
    plugin.updateMacTextInputSnapshot(from: element)
  }
#endif

  static func macTextInputDecision(
    for traits: MacOSTextInputTraits
  ) -> MacOSTextInputDecision {
    guard traits.enabled, traits.editable != false else {
      return MacOSTextInputDecision(active: false, secure: nil)
    }
    let secure = traits.subrole == kAXSecureTextFieldSubrole as String
    let knownTextRole = traits.role == kAXTextFieldRole as String
      || traits.role == kAXTextAreaRole as String
      || traits.role == kAXComboBoxRole as String
    let active = secure
      || traits.editable == true
      || (knownTextRole && traits.valueSettable)
    return MacOSTextInputDecision(
      active: active,
      secure: active ? secure : nil
    )
  }

  static func validatedMacOSTextInputCodeUnits(
    _ text: String
  ) -> [UniChar]? {
    guard !text.isEmpty, text.utf8.count <= 4096 else { return nil }
    for scalar in text.unicodeScalars {
      if scalar.value <= 0x1f || scalar.value == 0x7f {
        return nil
      }
    }
    let codeUnits = Array(text.utf16)
    return codeUnits.isEmpty ? nil : codeUnits
  }

#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
  private static func macAXString(
    _ element: AXUIElement,
    attribute: String
  ) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(
      element,
      attribute as CFString,
      &value
    ) == .success else {
      return nil
    }
    return value as? String
  }

  private static func macAXBool(
    _ element: AXUIElement,
    attribute: String
  ) -> Bool? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(
      element,
      attribute as CFString,
      &value
    ) == .success else {
      return nil
    }
    return value as? Bool
  }

  private static func macAXElement(
    _ element: AXUIElement,
    attribute: String
  ) -> AXUIElement? {
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        element,
        attribute as CFString,
        &value
      ) == .success,
      let value,
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else {
      return nil
    }
    return (value as! AXUIElement)
  }

  private static func macAXPoint(
    _ element: AXUIElement,
    attribute: String
  ) -> CGPoint? {
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        element,
        attribute as CFString,
        &value
      ) == .success,
      let value,
      CFGetTypeID(value) == AXValueGetTypeID()
    else {
      return nil
    }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cgPoint else { return nil }
    var point = CGPoint.zero
    return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
  }

  private static func macAXSize(
    _ element: AXUIElement,
    attribute: String
  ) -> CGSize? {
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        element,
        attribute as CFString,
        &value
      ) == .success,
      let value,
      CFGetTypeID(value) == AXValueGetTypeID()
    else {
      return nil
    }
    let axValue = value as! AXValue
    guard AXValueGetType(axValue) == .cgSize else { return nil }
    var size = CGSize.zero
    return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
  }

  private static func macAXFrame(_ element: AXUIElement) -> CGRect? {
    guard
      let position = macAXPoint(
        element,
        attribute: kAXPositionAttribute as String
      ),
      let size = macAXSize(
        element,
        attribute: kAXSizeAttribute as String
      ),
      size.width > 0,
      size.height > 0
    else {
      return nil
    }
    return CGRect(origin: position, size: size)
  }

  private static func macAXAttributeIsSettable(
    _ element: AXUIElement,
    attribute: String
  ) -> Bool {
    var settable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(
      element,
      attribute as CFString,
      &settable
    ) == .success && settable.boolValue
  }

  private static func macTextInputTraits(
    for element: AXUIElement
  ) -> MacOSTextInputTraits {
    let valueSettable = macAXAttributeIsSettable(
      element,
      attribute: kAXValueAttribute as String
    ) || macAXAttributeIsSettable(
      element,
      attribute: kAXSelectedTextAttribute as String
    ) || macAXAttributeIsSettable(
      element,
      attribute: kAXSelectedTextRangeAttribute as String
    )
    return MacOSTextInputTraits(
      role: macAXString(element, attribute: kAXRoleAttribute as String),
      subrole: macAXString(element, attribute: kAXSubroleAttribute as String),
      enabled: macAXBool(
        element,
        attribute: kAXEnabledAttribute as String
      ) ?? true,
      editable: macAXBool(
        element,
        attribute: kAXIsEditableAttribute as String
      ),
      valueSettable: valueSettable
    )
  }

  private static func inspectMacTextInputElement(
    _ element: AXUIElement,
    includeParentChain: Bool = false
  ) -> MacOSTextInputDecision {
    var candidates = [AXUIElement]()
    func appendUnique(_ candidate: AXUIElement) {
      if !candidates.contains(where: { CFEqual($0, candidate) }) {
        candidates.append(candidate)
      }
    }

    appendUnique(element)
    if let editableAncestor = macAXElement(
      element,
      attribute: kAXEditableAncestorAttribute as String
    ) {
      appendUnique(editableAncestor)
    }
    if let highestEditableAncestor = macAXElement(
      element,
      attribute: kAXHighestEditableAncestorAttribute as String
    ) {
      appendUnique(highestEditableAncestor)
    }
    if includeParentChain {
      var ancestor = element
      for _ in 0..<12 {
        guard let parent = macAXElement(
          ancestor,
          attribute: kAXParentAttribute as String
        ) else {
          break
        }
        appendUnique(parent)
        ancestor = parent
      }
    }
    for candidate in candidates {
      let decision = macTextInputDecision(
        for: macTextInputTraits(for: candidate)
      )
      if decision.active {
        return decision
      }
    }
    return MacOSTextInputDecision(active: false, secure: nil)
  }

  private static func inspectMacFocusedElement(
    _ application: AXUIElement
  ) -> MacOSTextInputDecision? {
    guard let focused = macAXElement(
      application,
      attribute: kAXFocusedUIElementAttribute as String
    ) else {
      return nil
    }
    return inspectMacTextInputElement(focused)
  }

  private static func inspectMacTextInputAtPosition(
    _ location: CGPoint
  ) -> MacOSTextInputDecision {
    let systemWide = AXUIElementCreateSystemWide()
    var hitElement: AXUIElement?
    if AXUIElementCopyElementAtPosition(
      systemWide,
      Float(location.x),
      Float(location.y),
      &hitElement
    ) == .success, let hitElement {
      let hitDecision = inspectMacTextInputElement(
        hitElement,
        includeParentChain: true
      )
      if hitDecision.active {
        return hitDecision
      }
    }

    // Browser accessibility providers sometimes expose the editable object as
    // the focused element but return a generic WebArea descendant for hit-test.
    // The frame check keeps an app-activation focus restore from opening the
    // keyboard when the remote click landed somewhere else.
    guard
      let application = macAXElement(
        systemWide,
        attribute: kAXFocusedApplicationAttribute as String
      ),
      let focused = macAXElement(
        application,
        attribute: kAXFocusedUIElementAttribute as String
      ),
      let frame = macAXFrame(focused),
      frame.contains(location)
    else {
      return MacOSTextInputDecision(active: false, secure: nil)
    }
    return inspectMacTextInputElement(focused, includeParentChain: true)
  }

  private func updateMacTextInputSnapshot(from element: AXUIElement) {
    macTextInputQueue.async { [weak self] in
      guard let self else { return }
      self.macTextInputSnapshot = Self.inspectMacTextInputElement(element)
      self.macTextInputSnapshotKnown = true
    }
  }

  private func refreshMacTextInputSnapshot(
    from application: AXUIElement
  ) {
    macTextInputQueue.async { [weak self] in
      guard let self else { return }
      if let decision = Self.inspectMacFocusedElement(application) {
        self.macTextInputSnapshot = decision
        self.macTextInputSnapshotKnown = true
      } else {
        self.macTextInputSnapshot = MacOSTextInputDecision(
          active: false,
          secure: nil
        )
        self.macTextInputSnapshotKnown = false
      }
    }
  }

  private func detachMacTextInputObserver() {
    if let observer = macTextInputObserver,
       let application = macTextInputObservedApplication {
      AXObserverRemoveNotification(
        observer,
        application,
        kAXFocusedUIElementChangedNotification as CFString
      )
      CFRunLoopRemoveSource(
        CFRunLoopGetMain(),
        AXObserverGetRunLoopSource(observer),
        .commonModes
      )
    }
    macTextInputObserver = nil
    macTextInputObservedApplication = nil
  }

  private func attachMacTextInputObserver(
    to runningApplication: NSRunningApplication
  ) {
    detachMacTextInputObserver()

    let application = AXUIElementCreateApplication(
      runningApplication.processIdentifier
    )
    AXUIElementSetMessagingTimeout(application, 0.2)
    var observer: AXObserver?
    guard AXObserverCreate(
      runningApplication.processIdentifier,
      Self.macTextInputObserverCallback,
      &observer
    ) == .success, let observer else {
      return
    }
    let refcon = Unmanaged.passUnretained(self).toOpaque()
    guard AXObserverAddNotification(
      observer,
      application,
      kAXFocusedUIElementChangedNotification as CFString,
      refcon
    ) == .success else {
      return
    }

    macTextInputObserver = observer
    macTextInputObservedApplication = application
    CFRunLoopAddSource(
      CFRunLoopGetMain(),
      AXObserverGetRunLoopSource(observer),
      .commonModes
    )
    refreshMacTextInputSnapshot(from: application)
  }

  private func startMacOSTextInputDecisionCapture() -> Bool {
    if macTextInputCaptureStarted { return true }
    guard AXIsProcessTrusted() else { return false }
    macTextInputCaptureStarted = true
    macTextInputWorkspaceObserver = NSWorkspace.shared.notificationCenter
      .addObserver(
        forName: NSWorkspace.didActivateApplicationNotification,
        object: nil,
        queue: .main
      ) { [weak self] notification in
        guard
          let self,
          let application = notification.userInfo?[
            NSWorkspace.applicationUserInfoKey
          ] as? NSRunningApplication
        else {
          return
        }
        self.attachMacTextInputObserver(to: application)
      }
    if let application = NSWorkspace.shared.frontmostApplication {
      attachMacTextInputObserver(to: application)
    }
    return true
  }

  private func stopMacOSTextInputDecisionCapture(resetSnapshot: Bool = true) {
    guard macTextInputCaptureStarted else { return }
    macTextInputCaptureStarted = false
    captureEpoch &+= 1
    if let macTextInputWorkspaceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(
        macTextInputWorkspaceObserver
      )
    }
    macTextInputWorkspaceObserver = nil
    detachMacTextInputObserver()
    guard resetSnapshot else { return }
    macTextInputQueue.async { [weak self] in
      guard let self else { return }
      self.macTextInputRequestSequence &+= 1
      self.macTextInputSnapshot = MacOSTextInputDecision(
        active: false,
        secure: nil
      )
      self.macTextInputSnapshotKnown = false
    }
  }

  func inspectMacTextInputAfterRemotePointerUp(
    editFocusRequestId: Int?,
    location: CGPoint?
  ) {
    guard
      macTextInputCaptureStarted,
      let editFocusRequestId,
      let location
    else {
      return
    }
    let epoch = captureEpoch
    macTextInputQueue.async { [weak self] in
      guard let self else { return }
      self.macTextInputRequestSequence &+= 1
      let sequence = self.macTextInputRequestSequence
      self.macTextInputQueue.asyncAfter(
        deadline: .now() + .milliseconds(50)
      ) { [weak self] in
        guard
          let self,
          sequence == self.macTextInputRequestSequence
        else {
          return
        }
        let decision = Self.inspectMacTextInputAtPosition(location)
        self.macTextInputSnapshot = decision
        self.macTextInputSnapshotKnown = true
        DispatchQueue.main.async { [weak self] in
          guard let self, self.captureEpoch == epoch, self.macTextInputCaptureStarted else { return }
          self.methodChannel?.invokeMethod(
            "onTextInputDecision",
            arguments: [
              "active": decision.active,
              "secure": decision.secure as Any,
              "editFocusRequestId": editFocusRequestId,
            ]
          )
        }
      }
    }
  }

#endif

  public static func performMacOSTextInput(_ text: String) -> Bool {
    guard let codeUnits = Self.validatedMacOSTextInputCodeUnits(text) else {
      return false
    }
    guard
      let keyDown = CGEvent(
        keyboardEventSource: nil,
        virtualKey: 0,
        keyDown: true
      ),
      let keyUp = CGEvent(
        keyboardEventSource: nil,
        virtualKey: 0,
        keyDown: false
      )
    else {
      return false
    }
    codeUnits.withUnsafeBufferPointer { buffer in
      keyDown.keyboardSetUnicodeString(
        stringLength: buffer.count,
        unicodeString: buffer.baseAddress
      )
      keyUp.keyboardSetUnicodeString(
        stringLength: buffer.count,
        unicodeString: buffer.baseAddress
      )
    }
    keyDown.flags = []
    keyUp.flags = []
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)
    return true
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startTextInputDecisionCapture":
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
      result(startMacOSTextInputDecisionCapture())
#else
      result(false)
#endif
    case "stopTextInputDecisionCapture":
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
      stopMacOSTextInputDecisionCapture()
#endif
      result(nil)
    case "performTextInput":
#if CLOUDPLAYPLUS_DMG_DISTRIBUTION
      guard
        let args = call.arguments as? [String: Any],
        let text = args["text"] as? String
      else {
        result(FlutterError(
          code: "INVALID_TEXT",
          message: "Text input must be a string",
          details: nil
        ))
        return
      }
      if Self.performMacOSTextInput(text) {
        result(nil)
      } else {
        result(FlutterError(
          code: "INVALID_TEXT",
          message: "Text input is invalid or too long",
          details: nil
        ))
      }
#else
      result(FlutterMethodNotImplemented)
#endif
    default: result(FlutterMethodNotImplemented)
    }
  }
}
