package com.cloudplayplus.hardware_simulator

import android.view.InputDevice
import android.view.KeyEvent
import io.flutter.plugin.common.MethodChannel

internal class LockedKeyboard(private val television: Boolean, private val channel: MethodChannel) {
  fun handle(event: KeyEvent): Boolean {
    if (event.source and InputDevice.SOURCE_KEYBOARD != InputDevice.SOURCE_KEYBOARD) {
      // TV 鼠标右键还会生成 Back，不能让宿主退出。
      return television && event.keyCode == KeyEvent.KEYCODE_BACK
    }
    val code = event.keyCode
    if (code == KeyEvent.KEYCODE_DPAD_CENTER && (!television || event.scanCode == 0)) {
      return true
    }
    channel.invokeMethod("onKeyboardButton", mapOf(
      "buttonId" to if (television) tvButton(code) else code,
      "isDown" to (event.action == KeyEvent.ACTION_DOWN)
    ))
    return true
  }

  private fun tvButton(code: Int) = when (code) {
    KeyEvent.KEYCODE_MENU -> 1082
    KeyEvent.KEYCODE_VOLUME_UP -> 1024
    KeyEvent.KEYCODE_VOLUME_DOWN -> 1025
    KeyEvent.KEYCODE_DPAD_UP -> 1019
    KeyEvent.KEYCODE_DPAD_DOWN -> 1020
    KeyEvent.KEYCODE_DPAD_LEFT -> 1021
    KeyEvent.KEYCODE_DPAD_RIGHT -> 1022
    KeyEvent.KEYCODE_DPAD_CENTER -> 1023
    else -> code
  }
}
