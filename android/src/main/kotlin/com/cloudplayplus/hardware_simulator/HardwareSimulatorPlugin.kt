package com.cloudplayplus.hardware_simulator

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.view.InputDevice
import android.view.View
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class HardwareSimulatorPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
  private lateinit var channel: MethodChannel
  private var activity: Activity? = null
  private var lockRequested = false
  private var pointer: PointerCapture? = null
  private var keyboard: LockedKeyboard? = null

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel = MethodChannel(binding.binaryMessenger, "hardware_simulator")
    channel.setMethodCallHandler(this)
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "getPlatformVersion" -> result.success("Android ${Build.VERSION.RELEASE}")
      "isMouseConnected" -> result.success(InputDevice.getDeviceIds().any {
        InputDevice.getDevice(it)?.supportsSource(InputDevice.SOURCE_MOUSE) == true
      })
      "lockCursor", "unlockCursor" -> {
        lockRequested = call.method == "lockCursor"
        if (lockRequested) startCapture() else stopCapture()
        result.success(null)
      }
      else -> result.notImplemented()
    }
  }

  private fun startCapture() {
    val host = activity ?: return
    if (keyboard == null && host is HardwareSimulatorActivityBridge) {
      val keys = LockedKeyboard(host.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK), channel)
      keyboard = keys
      host.registerLockedKeyEventHandler { keyboard === keys && keys.handle(it) }
    }
    if (pointer == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      val view = host.window.decorView.findViewById<View>(android.R.id.content) ?: return
      pointer = PointerCapture(view, channel).also { it.start() }
    }
  }

  private fun stopCapture() {
    if (keyboard != null) {
      keyboard = null
      (activity as? HardwareSimulatorActivityBridge)?.registerLockedKeyEventHandler(null)
    }
    pointer?.stop()
    pointer = null
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activity = binding.activity
    if (lockRequested) startCapture()
  }

  override fun onDetachedFromActivityForConfigChanges() {
    stopCapture()
    activity = null
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
    onAttachedToActivity(binding)

  override fun onDetachedFromActivity() {
    lockRequested = false
    onDetachedFromActivityForConfigChanges()
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    onDetachedFromActivity()
    channel.setMethodCallHandler(null)
  }
}
