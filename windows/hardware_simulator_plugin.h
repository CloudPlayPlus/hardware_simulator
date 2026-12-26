#ifndef FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_H_
#define FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <memory>
#include <mutex>
#include <optional>
#include <windows.h>
#include <vector>
#include <functional>
#include <map>
#include "capture/SmartKeyboardBlocker.h"
#include "input/pointer_coordinates.h"

#include "bridge/window_bindings.h"
#include "input/mouse_injector.h"
#include "input/runtime_lease.h"
#include "input/native_host_input.h"
#include "input/win_input_runtime.h"

namespace hardware_simulator {

std::optional<std::int64_t> ReadOptionalInt64(const flutter::EncodableMap* args, const char* key);

class PendingReplies;
class WindowsEditingEventMonitor;
struct WindowsTextInputDecision;

class HardwareSimulatorPlugin : public flutter::Plugin, private WindowBindings {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar,
                                    FlutterDesktopMessengerRef messenger);

  HardwareSimulatorPlugin();
  HardwareSimulatorPlugin(flutter::BinaryMessenger* messenger,
                          std::function<bool()> engine_available);

  virtual ~HardwareSimulatorPlugin();

  // Disallow copy and assign.
  HardwareSimulatorPlugin(const HardwareSimulatorPlugin&) = delete;
  HardwareSimulatorPlugin& operator=(const HardwareSimulatorPlugin&) = delete;


  // Called when a method is called on this plugin's channel from Dart.
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Immersive mode management
  void SetImmersiveMode(bool enabled);
  bool IsImmersiveModeEnabled() const { return immersive_mode_enabled_; }
  void OnKeyBlocked(const DWORD vk_code, bool isDown);

  // Cursor lock management
  void LockCursor();
  void UnlockCursor();
  void UnlockCursorAndReseed(double window_x_percent, double window_y_percent);
  bool IsCursorLocked() const { return cursor_locked_; }

  // Static monitor management
  static void UpdateStaticMonitors(bool notify = true);
  static std::vector<MonitorInfo> GetStaticMonitors();

  // Display count change callback management
  static void addDisplayCountChangedCallback(std::function<void(int)> callback, int callbackId);
  static void removeDisplayCountChangedCallback(int callbackId);
  static void notifyDisplayCountChanged(int displayCount);

 private:
  RuntimeLease<WinInputRuntime> runtime_;
  NativeHostInput native_host_input_;
  // Platform callbacks may be copied before a nested send removes an engine.
  std::shared_ptr<int> lifetime_ = std::make_shared<int>(0);
  std::unique_ptr<PendingReplies> pending_replies_;
  using Call = flutter::MethodCall<flutter::EncodableValue>;
  using Reply = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;
  bool HandleInput(const Call&, Reply&);
  bool HandleObservers(const Call&, Reply&);
  bool HandleGamepad(const Call&, Reply&);
  bool HandleDisplay(const Call&, Reply&);
  bool HandleSystem(const Call&, Reply&);
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::function<bool()> engine_available_;
  bool CanSendToFlutter() const;
  std::unique_ptr<WindowsEditingEventMonitor> windows_editing_event_monitor_;
  std::mutex windows_editing_event_mutex_;
  std::unique_ptr<WindowsTextInputDecision>
      pending_windows_text_input_decision_;
  bool windows_editing_message_posted_ = false;
  bool immersive_mode_enabled_ = false;

  // Cursor lock related members
  bool cursor_locked_ = false;
  RECT clip_rect_ = {0};
  POINT locked_cursor_pos_ = {0};  // 记录锁定时的鼠标位置
  float cursor_source_device_pixel_ratio_ = 1.0f;

  // Raw Input related members
  bool raw_input_registered_ = false;

  // Display count change callbacks
  static std::map<int, std::function<void(int)>> display_count_callbacks_;
  static std::mutex display_count_callbacks_mutex_;

  // Helper methods for cursor lock
  void CleanupCursorLock();
  bool StartWindowsEditingEventMonitor();
  void StopWindowsEditingEventMonitor();
  void QueueWindowsTextInputDecision(
      const WindowsTextInputDecision& decision);
  void SendWindowsTextInputDecision(
      const WindowsTextInputDecision& decision);
  HWND FindFlutterWindow();
  bool SubscribeToRawInputData();
  void UnsubscribeFromRawInputData();
};

}  // namespace hardware_simulator

#endif  // FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_H_
