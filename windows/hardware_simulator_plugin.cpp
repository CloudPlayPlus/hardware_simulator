#include "hardware_simulator_plugin.h"
#include "bridge/pending_replies.h"
#include "input/win_input_runtime.h"
#include "input/input_dispatcher.h"
#include "cpp_log_shim.h"
#include "cursor/cursor_monitor.h"
#include "gamepad/gamecontroller_manager.h"
#include "capture/windows_editing_event_monitor.h"
#include <flutter/standard_method_codec.h>
#include <commctrl.h>
#pragma comment(lib, "comctl32.lib")

namespace hardware_simulator {

LRESULT CALLBACK CursorReseedSubclassProc(
    HWND window,
    UINT message,
    WPARAM wparam,
    LPARAM lparam,
    UINT_PTR subclass_id,
    DWORD_PTR reference_data) {
  if (message == WM_MOUSEMOVE &&
      GetMessageExtraInfo() == kCursorReseedExtraInfo) {
    return 0;
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

std::map<int, std::function<void(int)>> HardwareSimulatorPlugin::display_count_callbacks_;
std::mutex HardwareSimulatorPlugin::display_count_callbacks_mutex_;

void HardwareSimulatorPlugin::UpdateStaticMonitors(bool notify) {
    std::vector<MonitorInfo> monitors;
    // New implementation using EnumDisplayDevices
    DISPLAY_DEVICE displayDevice;
    displayDevice.cb = sizeof(DISPLAY_DEVICE);

    for (DWORD deviceNum = 0; EnumDisplayDevices(NULL, deviceNum, &displayDevice, 0); deviceNum++) {
        if (displayDevice.StateFlags & DISPLAY_DEVICE_ACTIVE) {
            DEVMODE devMode;
            devMode.dmSize = sizeof(DEVMODE);

            if (EnumDisplaySettings(displayDevice.DeviceName, ENUM_CURRENT_SETTINGS, &devMode)) {
                MonitorInfo info;
                info.rect.left = devMode.dmPosition.x;
                info.rect.top = devMode.dmPosition.y;
                info.rect.right = devMode.dmPosition.x + devMode.dmPelsWidth;
                info.rect.bottom = devMode.dmPosition.y + devMode.dmPelsHeight;
                info.is_primary = (displayDevice.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE) != 0;
                info.screen_id = static_cast<int>(deviceNum);

                monitors.push_back(info);
            }
        }
    }

#if defined(CPP_LOG_AVAILABLE) && defined(CPP_INPUT_MAPPING_DIAGNOSTICS)
    wchar_t desktop_name[256]{};
    ReadMappingDesktopName(GetThreadDesktop(GetCurrentThreadId()), desktop_name);
    CPPLOG_INFO("INPUT_MAPPING", "stage=native.snapshot pid=%lu tid=%lu desktop=%ls count=%zu virtual=%d,%d,%d,%d",
        GetCurrentProcessId(), GetCurrentThreadId(), desktop_name, monitors.size(),
        GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN),
        GetSystemMetrics(SM_CXVIRTUALSCREEN), GetSystemMetrics(SM_CYVIRTUALSCREEN));
    for (const auto& monitor : monitors) {
        CPPLOG_INFO("INPUT_MAPPING", "stage=native.snapshot.entry pid=%lu raw=%d primary=%d bounds=%ld,%ld,%ld,%ld",
            GetCurrentProcessId(), monitor.screen_id, monitor.is_primary,
            monitor.rect.left, monitor.rect.top, monitor.rect.right, monitor.rect.bottom);
    }
#endif
    // Check if display count changed and notify callbacks
    int current_display_count = static_cast<int>(monitors.size());

    PublishMonitors(std::move(monitors));
    if (notify) notifyDisplayCountChanged(current_display_count);
}

std::vector<MonitorInfo> HardwareSimulatorPlugin::GetStaticMonitors() {
    return get_monitors();
}

// static
void HardwareSimulatorPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar,
    FlutterDesktopMessengerRef messenger) {
  auto plugin = std::make_unique<HardwareSimulatorPlugin>(
      registrar->messenger(), [messenger] {
        return FlutterDesktopMessengerIsAvailable(messenger);
      });
  auto plugin_pointer = plugin.get();

  plugin->registrar_ = registrar;  // Save registrar reference
  if (auto *view = registrar->GetView()) {
    plugin->flutter_view_window_ = view->GetNativeWindow();
    if (plugin->flutter_view_window_ != nullptr) {
      SetWindowSubclass(
          plugin->flutter_view_window_,
          CursorReseedSubclassProc,
          reinterpret_cast<UINT_PTR>(plugin_pointer),
          0);
    }
  }
  plugin->cursor_source_device_pixel_ratio_ =
      CursorMonitor::sourceDevicePixelRatioForWindow(
          plugin->flutter_view_window_);

  plugin->channel_->SetMethodCallHandler(
      [plugin_pointer, alive = std::weak_ptr<int>(plugin->lifetime_)](const auto& call, auto result) {
        if (alive.expired()) return;
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  // start to monitor display resolution and DPI.
  HardwareSimulatorPlugin::UpdateStaticMonitors();
  plugin->dpi_monitor_proc_id_ = registrar->RegisterTopLevelWindowProcDelegate(
      [](HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) -> std::optional<LRESULT> {
          if (message == WM_DPICHANGED || message == WM_DISPLAYCHANGE) {
              HardwareSimulatorPlugin::UpdateStaticMonitors();
          }
          return std::nullopt;
      });
  registrar->AddPlugin(std::move(plugin));
}

HardwareSimulatorPlugin::HardwareSimulatorPlugin()
    : pending_replies_(std::make_unique<PendingReplies>([this] { return CanSendToFlutter(); })) {}

HardwareSimulatorPlugin::HardwareSimulatorPlugin(
    flutter::BinaryMessenger* messenger, std::function<bool()> engine_available)
    : HardwareSimulatorPlugin() {
  engine_available_ = std::move(engine_available);
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "hardware_simulator", &flutter::StandardMethodCodec::GetInstance());
}

bool HardwareSimulatorPlugin::CanSendToFlutter() const {
  // Platform-thread events can run after Flutter detaches its engine but
  // before this plugin is destroyed. A live channel alone is insufficient.
  return channel_ && engine_available_();
}

HardwareSimulatorPlugin::~HardwareSimulatorPlugin() {
    // PeekMessageW below can dispatch out-of-context WinEvents synchronously.
    // Disable sends first, then remove our callbacks before pumping messages.
    lifetime_.reset();
    channel_.reset();
    pending_replies_.reset();
    cursor_image_ids_.Clear(CursorMonitor::endHook);
    cursor_position_ids_.Clear(CursorMonitor::endPositionHook);
    display_callback_ids_.Clear(removeDisplayCountChangedCallback);
    if (immersive_mode_enabled_) SetImmersiveMode(false);
    if (rumble_window_) GameControllerManager::StopRumbleNotifications(reinterpret_cast<uintptr_t>(this));
    if (rumble_proc_id_ && registrar_) registrar_->UnregisterTopLevelWindowProcDelegate(*rumble_proc_id_);
    // Late rumble cookies are invalid. Draining this HWND would consume
    // messages belonging to other registrations sharing the root window.
    StopWindowsEditingEventMonitor();
    if (flutter_view_window_ != nullptr) {
        RemoveWindowSubclass(
            flutter_view_window_,
            CursorReseedSubclassProc,
            reinterpret_cast<UINT_PTR>(this));
        flutter_view_window_ = nullptr;
    }
    CleanupCursorLock();
    if (dpi_monitor_proc_id_.has_value()) {
        registrar_->UnregisterTopLevelWindowProcDelegate(dpi_monitor_proc_id_.value());
        dpi_monitor_proc_id_.reset();
    }
}

}  // namespace hardware_simulator
