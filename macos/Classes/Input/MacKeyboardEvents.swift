import Cocoa

enum MacKeyboardEvents {
  // Caller owns the pressed-key state. No Viewer repeat timer or global reset.
  static func postKey(source: CGEventSource?, macKeyCode: CGKeyCode,
                             isDown: Bool, flags: CGEventFlags, isRepeat: Bool) -> Bool {
      // Create and post the keyboard event.
      //
      // 私有source与远端pressed表隔离本机modifier，不继承旧session-state中的Fn。
      // 普通键去掉Fn/NumPad；仅精确Ctrl+方向键补secondaryFn，macOS系统动作需要它。
      // modifier的keyUp继续从剩余pressed表构造flags，完整组合释放后不保留Fn。
      let event = CGEvent(
        keyboardEventSource: source,
        virtualKey: macKeyCode,
        keyDown: isDown
      )
      event?.flags = MacOSSystemShortcutRouter.hostFlags(code: Int(macKeyCode), flags: flags)
      // Keep Shift/Control/Option/Command as ordinary keyDown/keyUp events.
      // Recasting them as flagsChanged can leave the combined session modifier
      // state latched after key-up (for example, after remote Ctrl+Tab).
      if isDown {
          event?.setIntegerValueField(
            .keyboardEventAutorepeat,
            value: isRepeat ? 1 : 0
          )
      }
      event?.post(tap: .cghidEventTap)
      return event != nil
  }

  static func keyboardFlagsForPressedKeyCodes(
      _ pressedKeyCodes: [CGKeyCode],
      capsLockEnabled: Bool = false
  ) -> CGEventFlags {
      var flags: CGEventFlags = []
      // Modifier state for injected input must come from our own pressed-key
      // table. Inheriting the host's physical modifiers makes a remote chord
      // nondeterministic, while omitting these flags makes Command+A arrive as
      // a plain A on macOS.
      if capsLockEnabled {
          flags.insert(.maskAlphaShift)
      }
      for keyCode in pressedKeyCodes {
          switch keyCode {
          case 0x38, 0x3C:
              flags.insert(.maskShift)
          case 0x3B, 0x3E:
              flags.insert(.maskControl)
          case 0x3A, 0x3D:
              flags.insert(.maskAlternate)
          case 0x36, 0x37:
              flags.insert(.maskCommand)
          default:
              break
          }
      }
      return flags
  }

  static func capsLockFlagsForKeyEvent(
      currentFlags: CGEventFlags,
      isDown: Bool,
      capsLockEnabled: Bool? = nil
  ) -> CGEventFlags? {
      // Caps Lock is a status key on macOS. Its release does not create a
      // second state change; the next press flips AlphaShift back instead.
      guard isDown else {
          return nil
      }

      var flags = currentFlags
      flags.remove([.maskSecondaryFn, .maskNumericPad])
      let nextCapsLockEnabled = capsLockEnabled ?? !flags.contains(.maskAlphaShift)
      if nextCapsLockEnabled {
          flags.insert(.maskAlphaShift)
      } else {
          flags.remove(.maskAlphaShift)
      }
      return flags
  }

}
