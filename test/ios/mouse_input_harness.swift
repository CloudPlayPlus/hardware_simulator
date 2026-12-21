// swiftc ios/Classes/IOSMouseCapture.swift test/ios/mouse_input_harness.swift -o /tmp/ios-mouse && /tmp/ios-mouse
import Foundation

@main struct MouseInputHarness {
    static func main() {
        let first = NSObject()
        let second = NSObject()
        let a = ObjectIdentifier(first)
        let b = ObjectIdentifier(second)
        var capture = IOSMouseCapture()
        assert(!capture.hasMouse && !capture.recordHover())
        capture.requested = true
        assert(!capture.hasMouse && capture.recordHover())
        capture.connect(a)
        assert(capture.hasMouse && capture.receivedHover)
        assert(capture.update(a, button: 4, pressed: true))
        capture.connect(a)
        assert(!capture.update(a, button: 4, pressed: true))
        assert(capture.update(a, button: 5, pressed: true))
        capture.connect(b)
        assert(capture.update(a, button: 1, pressed: true))
        assert(!capture.update(b, button: 1, pressed: true))
        assert(!capture.update(a, button: 1, pressed: false))
        assert(capture.update(b, button: 1, pressed: false))
        assert(!capture.update(b, button: 4, pressed: true))
        assert(capture.disconnect(a) == [5])
        assert(!capture.update(a, button: 1, pressed: true))
        assert(capture.hasMouse)
        assert(capture.disconnect(b) == [4])
        assert(!capture.receivedHover)
        assert(!capture.hasMouse)
        capture.connect(a)
        assert(capture.update(a, button: 1, pressed: true))
        capture.requested = false
        assert(!capture.hasMouse && !capture.recordHover())
        assert(!capture.update(a, button: 1, pressed: false))
        capture.requested = true
        capture.connect(a)
        assert(capture.update(a, button: 1, pressed: true))
        assert(capture.update(a, button: 1, pressed: false))
        assert(IOSMouseCapture.padScroll(x: 0, y: 1) == (-1.0, 0.0))
        assert(IOSMouseCapture.padScroll(x: -2, y: 0) == (0.0, 2.0))
        assert(capture.update(a, button: 3, pressed: true))
        assert(capture.update(a, button: 1, pressed: true))
        assert(capture.disconnect(a) == [1, 3])
        assert(capture.disconnect(a).isEmpty)
        capture.connect(a)
        assert(!capture.update(a, button: 3, pressed: false))
        assert(capture.update(a, button: 3, pressed: true))
        assert(capture.disconnect(a) == [3])
        assert(IOSMouseCapture.scroll(x: 0, y: 1) == (0.0, -1.0))
        assert(IOSMouseCapture.scroll(x: -2, y: 0) == (-2.0, 0.0))
    }
}
