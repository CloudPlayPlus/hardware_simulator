package com.cloudplayplus.hardware_simulator

import android.annotation.TargetApi
import android.os.Build
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewTreeObserver
import io.flutter.plugin.common.MethodChannel

@TargetApi(Build.VERSION_CODES.O)
internal class PointerCapture(private val view: View, private val channel: MethodChannel) :
  View.OnAttachStateChangeListener, ViewTreeObserver.OnWindowFocusChangeListener {
  private val focusable = view.focusable
  private val touchFocusable = view.isFocusableInTouchMode
  private var observer: ViewTreeObserver? = null
  private var active = false

  fun start() {
    active = true
    view.isFocusable = true
    view.isFocusableInTouchMode = true
    view.setOnCapturedPointerListener { _, event -> active && handle(event) }
    view.addOnAttachStateChangeListener(this)
    if (view.isAttachedToWindow) onViewAttachedToWindow(view)
  }

  fun stop() {
    active = false
    view.setOnCapturedPointerListener(null)
    view.removeOnAttachStateChangeListener(this)
    unbind()
    view.isFocusableInTouchMode = touchFocusable
    view.setFocusable(focusable)
  }

  override fun onViewAttachedToWindow(view: View) {
    if (!active || observer != null) return
    observer = view.viewTreeObserver.also { it.addOnWindowFocusChangeListener(this) }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      view.requestUnbufferedDispatch(InputDevice.SOURCE_CLASS_TRACKBALL)
    }
    onWindowFocusChanged(view.hasWindowFocus())
  }

  override fun onWindowFocusChanged(hasFocus: Boolean) {
    if (active && hasFocus && observer != null) {
      view.requestFocus()
      view.requestPointerCapture()
    }
  }

  override fun onViewDetachedFromWindow(view: View) = unbind()

  private fun unbind() {
    val tree = observer ?: return
    observer = null
    if (tree.isAlive) tree.removeOnWindowFocusChangeListener(this)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && view.isAttachedToWindow) {
      view.requestUnbufferedDispatch(InputDevice.SOURCE_CLASS_NONE)
    }
    view.releasePointerCapture()
  }

  private fun handle(event: MotionEvent): Boolean {
    when (event.actionMasked) {
      MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_MOVE ->
        channel.invokeMethod("onCursorMoved", mapOf(
          "dx" to CapturedMouseMotion.deltaX(event), "dy" to CapturedMouseMotion.deltaY(event)
        ))
      MotionEvent.ACTION_SCROLL ->
        channel.invokeMethod("onCursorScroll", mapOf(
          "dx" to event.getAxisValue(MotionEvent.AXIS_HSCROLL),
          "dy" to event.getAxisValue(MotionEvent.AXIS_VSCROLL)
        ))
      MotionEvent.ACTION_BUTTON_PRESS, MotionEvent.ACTION_BUTTON_RELEASE -> {
        val button = when (event.actionButton) {
          MotionEvent.BUTTON_PRIMARY -> 1
          MotionEvent.BUTTON_TERTIARY -> 2
          MotionEvent.BUTTON_SECONDARY, MotionEvent.BUTTON_BACK -> 3
          else -> event.actionButton
        }
        channel.invokeMethod("onCursorButton", mapOf(
          "buttonId" to button, "isDown" to (event.actionMasked == MotionEvent.ACTION_BUTTON_PRESS)
        ))
      }
      else -> return false
    }
    return true
  }
}
