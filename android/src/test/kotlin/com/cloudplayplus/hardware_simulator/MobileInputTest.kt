package com.cloudplayplus.hardware_simulator

import android.app.Activity
import android.content.pm.PackageManager
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewTreeObserver
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.mockito.ArgumentCaptor
import org.mockito.Mockito.*

internal class MobileInputTest {
  private val channel = mock(MethodChannel::class.java)

  private fun key(code: Int, scan: Int = 1, source: Int = InputDevice.SOURCE_KEYBOARD): KeyEvent {
    val event = mock(KeyEvent::class.java)
    `when`(event.source).thenReturn(source)
    `when`(event.keyCode).thenReturn(code)
    `when`(event.scanCode).thenReturn(scan)
    return event
  }

  @Test
  fun televisionForwardsDownAndUpOnce() {
    val keyboard = LockedKeyboard(true, channel)
    for ((code, id) in mapOf(
      KeyEvent.KEYCODE_MENU to 1082, KeyEvent.KEYCODE_VOLUME_UP to 1024,
      KeyEvent.KEYCODE_VOLUME_DOWN to 1025, KeyEvent.KEYCODE_DPAD_UP to 1019,
      KeyEvent.KEYCODE_DPAD_DOWN to 1020, KeyEvent.KEYCODE_DPAD_LEFT to 1021,
      KeyEvent.KEYCODE_DPAD_RIGHT to 1022, KeyEvent.KEYCODE_DPAD_CENTER to 1023,
      KeyEvent.KEYCODE_A to KeyEvent.KEYCODE_A
    )) {
      val event = key(code)
      for (down in listOf(true, false)) {
        `when`(event.action).thenReturn(if (down) KeyEvent.ACTION_DOWN else KeyEvent.ACTION_UP)
        assertTrue(keyboard.handle(event))
        verify(channel).invokeMethod("onKeyboardButton", mapOf("buttonId" to id, "isDown" to down))
      }
    }
    verifyNoMoreInteractions(channel)
  }

  @Test
  fun centerAndMouseBackRespectHostConsumption() {
    val phone = LockedKeyboard(false, channel)
    val tv = LockedKeyboard(true, channel)
    val back = key(KeyEvent.KEYCODE_BACK, source = InputDevice.SOURCE_MOUSE)
    assertFalse(phone.handle(back))
    assertTrue(tv.handle(back))
    assertTrue(tv.handle(key(KeyEvent.KEYCODE_DPAD_CENTER, 0)))
    assertTrue(phone.handle(key(KeyEvent.KEYCODE_DPAD_CENTER)))
    assertFalse(tv.handle(key(KeyEvent.KEYCODE_A, source = InputDevice.SOURCE_MOUSE)))
    verifyNoInteractions(channel)
  }

  @Test
  fun pointerStopsForwardingAndReleasesView() {
    val view = mock(View::class.java)
    val tree = mock(ViewTreeObserver::class.java)
    `when`(view.isAttachedToWindow).thenReturn(true)
    `when`(view.hasWindowFocus()).thenReturn(true)
    `when`(view.viewTreeObserver).thenReturn(tree)
    `when`(tree.isAlive).thenReturn(true)
    val capture = PointerCapture(view, channel)
    capture.start()
    verify(view).requestPointerCapture()
    val listener = ArgumentCaptor.forClass(View.OnCapturedPointerListener::class.java)
    verify(view).setOnCapturedPointerListener(listener.capture())
    val event = mock(MotionEvent::class.java)
    `when`(event.actionMasked).thenReturn(MotionEvent.ACTION_BUTTON_PRESS)
    `when`(event.actionButton).thenReturn(MotionEvent.BUTTON_BACK)
    assertTrue(listener.value.onCapturedPointer(view, event))
    `when`(event.actionMasked).thenReturn(MotionEvent.ACTION_BUTTON_RELEASE)
    assertTrue(listener.value.onCapturedPointer(view, event))
    verify(channel).invokeMethod("onCursorButton", mapOf("buttonId" to 3, "isDown" to false))
    `when`(event.actionMasked).thenReturn(MotionEvent.ACTION_SCROLL)
    `when`(event.getAxisValue(MotionEvent.AXIS_HSCROLL)).thenReturn(-1.5f)
    `when`(event.getAxisValue(MotionEvent.AXIS_VSCROLL)).thenReturn(2f)
    assertTrue(listener.value.onCapturedPointer(view, event))
    verify(channel).invokeMethod("onCursorScroll", mapOf("dx" to -1.5f, "dy" to 2f))
    `when`(event.actionMasked).thenReturn(MotionEvent.ACTION_MOVE)
    `when`(event.source).thenReturn(InputDevice.SOURCE_MOUSE_RELATIVE)
    `when`(event.getAxisValue(MotionEvent.AXIS_X)).thenReturn(0.5f)
    assertTrue(listener.value.onCapturedPointer(view, event))
    verify(channel).invokeMethod("onCursorMoved", mapOf("dx" to 0.5f, "dy" to 0f))
    capture.stop()
    verify(view).setOnCapturedPointerListener(null)
    verify(view).releasePointerCapture()
    verify(view).removeOnAttachStateChangeListener(capture)
    verify(tree).removeOnWindowFocusChangeListener(capture)
    assertFalse(listener.value.onCapturedPointer(view, event))
    verify(channel).invokeMethod("onCursorButton", mapOf("buttonId" to 3, "isDown" to true))
  }

  @Test
  fun configurationChangeRestoresLockButEngineDetachClearsIt() {
    val plugin = HardwareSimulatorPlugin()
    val engine = mock(FlutterPlugin.FlutterPluginBinding::class.java)
    val messenger = mock(BinaryMessenger::class.java)
    `when`(engine.binaryMessenger).thenReturn(messenger)
    plugin.onAttachedToEngine(engine)
    val result = mock(MethodChannel.Result::class.java)
    fun host(): ActivityPluginBinding {
      val binding = mock(ActivityPluginBinding::class.java)
      val activity = mock(Activity::class.java, withSettings().extraInterfaces(HardwareSimulatorActivityBridge::class.java))
      val pm = mock(PackageManager::class.java)
      `when`(binding.activity).thenReturn(activity)
      `when`(activity.packageManager).thenReturn(pm)
      return binding
    }
    val first = host()
    val second = host()
    plugin.onAttachedToActivity(first)
    repeat(2) { plugin.onMethodCall(MethodCall("lockCursor", null), result) }
    val old = first.activity as HardwareSimulatorActivityBridge
    val handler = ArgumentCaptor.forClass(Function1::class.java)
    @Suppress("UNCHECKED_CAST")
    verify(old).registerLockedKeyEventHandler(handler.capture() as ((KeyEvent) -> Boolean)?)
    @Suppress("UNCHECKED_CAST")
    val stale = handler.value as (KeyEvent) -> Boolean
    plugin.onDetachedFromActivityForConfigChanges()
    verify(old).registerLockedKeyEventHandler(null)
    plugin.onReattachedToActivityForConfigChanges(second)
    assertFalse(stale(key(KeyEvent.KEYCODE_A)))
    val next = second.activity as HardwareSimulatorActivityBridge
    verify(next).registerLockedKeyEventHandler(notNull())
    plugin.onDetachedFromEngine(engine)
    verify(next).registerLockedKeyEventHandler(null)
    plugin.onAttachedToEngine(engine)
    plugin.onAttachedToActivity(second)
    verify(next).registerLockedKeyEventHandler(notNull())
    plugin.onMethodCall(MethodCall("lockCursor", null), result)
    repeat(2) { plugin.onMethodCall(MethodCall("unlockCursor", null), result) }
    verify(next, times(2)).registerLockedKeyEventHandler(null)

    // An unlock while there is no Activity must cancel the pending re-lock.
    plugin.onMethodCall(MethodCall("lockCursor", null), result)
    plugin.onDetachedFromActivityForConfigChanges()
    plugin.onMethodCall(MethodCall("unlockCursor", null), result)
    val third = host()
    plugin.onReattachedToActivityForConfigChanges(third)
    val bridge = third.activity as HardwareSimulatorActivityBridge
    verify(bridge, never()).registerLockedKeyEventHandler(notNull())

    // A normal detach must not transfer capture to a different Activity.
    plugin.onMethodCall(MethodCall("lockCursor", null), result)
    verify(bridge).registerLockedKeyEventHandler(notNull())
    plugin.onDetachedFromActivity()
    verify(bridge).registerLockedKeyEventHandler(null)
    val fourth = host()
    plugin.onAttachedToActivity(fourth)
    verify(fourth.activity as HardwareSimulatorActivityBridge, never())
      .registerLockedKeyEventHandler(notNull())
    plugin.onDetachedFromEngine(engine)
  }
}
