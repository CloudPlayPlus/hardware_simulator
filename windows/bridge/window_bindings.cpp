#include "../hardware_simulator_plugin.h"
#include "../input/input_dispatcher.h"
#include "../capture/windows_editing_event_monitor.h"
#include <algorithm>
#include <hidusage.h>
#pragma warning(disable:4244)

namespace hardware_simulator {

constexpr wchar_t kWindowsTextInputDecisionMessageName[] =
    L"CloudPlayPlus.HardwareSimulator.WindowsTextInputDecision";
bool HardwareSimulatorPlugin::StartWindowsEditingEventMonitor() {
  if (windows_editing_event_monitor_ &&
      windows_editing_event_monitor_->is_running()) {
    return true;
  }
  if (windows_editing_event_monitor_ || windows_editing_proc_id_.has_value()) {
    StopWindowsEditingEventMonitor();
  }
  if (registrar_ == nullptr) {
    return false;
  }

  windows_editing_window_ = FindFlutterWindow();
  windows_editing_message_id_ =
      RegisterWindowMessageW(kWindowsTextInputDecisionMessageName);
  if (windows_editing_window_ == nullptr || windows_editing_message_id_ == 0) {
    StopWindowsEditingEventMonitor();
    return false;
  }

  windows_editing_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
      [this](HWND, UINT message, WPARAM wparam,
             LPARAM) -> std::optional<LRESULT> {
        if (message != windows_editing_message_id_ ||
            wparam != reinterpret_cast<WPARAM>(this)) {
          return std::nullopt;
        }

        std::unique_ptr<WindowsTextInputDecision> decision;
        {
          std::lock_guard<std::mutex> lock(windows_editing_event_mutex_);
          decision = std::move(pending_windows_text_input_decision_);
          windows_editing_message_posted_ = false;
        }
        if (decision) {
          SendWindowsTextInputDecision(*decision);
        }
        return 0;
      });

  windows_editing_event_monitor_ =
      std::make_unique<WindowsEditingEventMonitor>(
          [this](const WindowsTextInputDecision& decision) {
            QueueWindowsTextInputDecision(decision);
          });
  if (!windows_editing_event_monitor_->Start()) {
    StopWindowsEditingEventMonitor();
    return false;
  }
  return true;
}

void HardwareSimulatorPlugin::StopWindowsEditingEventMonitor() {
  windows_editing_event_monitor_.reset();

  {
    std::lock_guard<std::mutex> lock(windows_editing_event_mutex_);
    pending_windows_text_input_decision_.reset();
    windows_editing_message_posted_ = false;
  }
  if (windows_editing_window_ != nullptr &&
      windows_editing_message_id_ != 0) {
    MSG message = {};
    while (PeekMessageW(&message, windows_editing_window_,
                        windows_editing_message_id_,
                        windows_editing_message_id_, PM_REMOVE)) {
    }
  }
  if (registrar_ != nullptr && windows_editing_proc_id_.has_value()) {
    registrar_->UnregisterTopLevelWindowProcDelegate(
        windows_editing_proc_id_.value());
  }
  windows_editing_proc_id_.reset();
  windows_editing_window_ = nullptr;
  windows_editing_message_id_ = 0;
}

void HardwareSimulatorPlugin::QueueWindowsTextInputDecision(
    const WindowsTextInputDecision& decision) {
  std::lock_guard<std::mutex> lock(windows_editing_event_mutex_);
  pending_windows_text_input_decision_ =
      std::make_unique<WindowsTextInputDecision>(decision);
  if (windows_editing_message_posted_) {
    return;
  }
  windows_editing_message_posted_ = true;
  if (!PostMessageW(windows_editing_window_, windows_editing_message_id_,
                    reinterpret_cast<WPARAM>(this), 0)) {
    pending_windows_text_input_decision_.reset();
    windows_editing_message_posted_ = false;
  }
}

void HardwareSimulatorPlugin::SendWindowsTextInputDecision(
    const WindowsTextInputDecision& decision) {
  if (!CanSendToFlutter()) {
    return;
  }
  flutter::EncodableMap message;
  message[flutter::EncodableValue("active")] =
      flutter::EncodableValue(decision.active);
  message[flutter::EncodableValue("secure")] =
      decision.secure.has_value()
          ? flutter::EncodableValue(decision.secure.value())
          : flutter::EncodableValue();
  message[flutter::EncodableValue("editFocusRequestId")] =
      decision.edit_focus_request_id.has_value()
          ? flutter::EncodableValue(decision.edit_focus_request_id.value())
          : flutter::EncodableValue();
  channel_->InvokeMethod(
      "onTextInputDecision",
      std::make_unique<flutter::EncodableValue>(message));
}


void HardwareSimulatorPlugin::SetImmersiveMode(bool enabled) {
    // The keyboard hook is process-wide. Transfer it when its owner leaves.
    static std::vector<HardwareSimulatorPlugin*> owners;
    if (immersive_mode_enabled_ == enabled) return;
    immersive_mode_enabled_ = enabled;
    if (enabled) {
        owners.push_back(this);
        if (owners.size() > 1) return;
    } else {
        const bool active = owners.front() == this;
        owners.erase(std::find(owners.begin(), owners.end(), this));
        if (!active) return;
        SmartKeyboardBlocker::StopBlocking();
        SmartKeyboardBlocker::SetCallback(nullptr);
        if (owners.empty()) return;
    }
    auto* owner = owners.front();
    SmartKeyboardBlocker::StartBlocking(owner->FindFlutterWindow(),
        [owner](DWORD key, bool down) { owner->OnKeyBlocked(key, down); });
}

void HardwareSimulatorPlugin::OnKeyBlocked(const DWORD vk_code, bool isDown) {
    // Notify Dart layer via method channel that a key was blocked
    if (CanSendToFlutter()) {
        flutter::EncodableMap message;
        message[flutter::EncodableValue("keyCode")] = flutter::EncodableValue(static_cast<int>(vk_code));
        message[flutter::EncodableValue("isDown")] = flutter::EncodableValue(isDown);

        channel_->InvokeMethod("onKeyBlocked",
            std::make_unique<flutter::EncodableValue>(message));
    }
}

// Windows accepts only one raw mouse target per process. A new lock
// relinquishes the previous registration before installing its own.
static HardwareSimulatorPlugin* cursor_owner = nullptr;

void HardwareSimulatorPlugin::LockCursor() {
    if (cursor_locked_) {
        return; // Already locked
    }

    //if (!SmartKeyboardBlocker::IsTargetWindowActive()) return;

    // Find Flutter window
    main_window_ = FindFlutterWindow();
    if (!main_window_) {
        return; // Could not find Flutter window
    }

    if (cursor_owner) cursor_owner->UnlockCursor();

    // Get current cursor position and lock it there
    if (!GetCursorPos(&locked_cursor_pos_)) {
        return; // Could not get cursor position
    }

    // Set clip rectangle to current cursor position (1x1 pixel)
    clip_rect_.left = locked_cursor_pos_.x;
    clip_rect_.top = locked_cursor_pos_.y;
    clip_rect_.right = locked_cursor_pos_.x;
    clip_rect_.bottom = locked_cursor_pos_.y;

    // Clip cursor to current position
    if (!ClipCursor(&clip_rect_)) {
        return; // Failed to clip cursor
    }

    cursor_locked_ = true;
    ShowCursor(!cursor_locked_);
    // Subscribe to Raw Input for mouse movement tracking
    if (!SubscribeToRawInputData()) {
        // If Raw Input fails, unlock cursor
        ClipCursor(nullptr);
        cursor_locked_ = false;
        ShowCursor(!cursor_locked_);
        return;
    }
}

void HardwareSimulatorPlugin::UnlockCursor() {
    if (!cursor_locked_) {
        return; // Already unlocked
    }

    // Unclip cursor
    ClipCursor(nullptr);

    // Unsubscribe from Raw Input
    UnsubscribeFromRawInputData();

    cursor_locked_ = false;
    ShowCursor(!cursor_locked_);
    main_window_ = nullptr;
}

void HardwareSimulatorPlugin::UnlockCursorAndReseed(
    double window_x_percent,
    double window_y_percent) {
    if (!cursor_locked_) {
        return;
    }

    HWND target_window = main_window_;

    ClipCursor(nullptr);
    UnsubscribeFromRawInputData();
    cursor_locked_ = false;

    // SendInput moves the physical cursor, while dwExtraInfo lets the window
    // procedure consume this exact synthetic WM_MOUSEMOVE before Flutter sees
    // it. No coordinate comparison or timing window is involved.
    performMouseMoveToWindowPosition(
        window_x_percent,
        window_y_percent,
        target_window,
        kCursorReseedExtraInfo);

    ShowCursor(!cursor_locked_);
    main_window_ = nullptr;
}

HWND HardwareSimulatorPlugin::FindFlutterWindow() {
    if (!registrar_) return nullptr;

    // Get the native window from registrar
    if (!flutter_view_window_) return nullptr;
    HWND native_window = GetParent(flutter_view_window_);
    if (native_window) {
        return native_window;
    }

    // Fallback: try to find Flutter window by class name
    HWND flutter_window = FindWindow(L"FLUTTER_RUNNER_WIN32_WINDOW", nullptr);
    if (flutter_window) {
        return flutter_window;
    }

    // Try alternative window class names
    flutter_window = FindWindow(L"FlutterWindow", nullptr);
    if (flutter_window) {
        return flutter_window;
    }

    return nullptr;
}

void HardwareSimulatorPlugin::CleanupCursorLock() {
    if (cursor_locked_) {
        UnlockCursor();
    }
}

bool HardwareSimulatorPlugin::SubscribeToRawInputData() {
    if (raw_input_registered_) {
        return true;
    }

    if (!registrar_) return false;

    // Register raw input device
    RAWINPUTDEVICE rid[1];
    rid[0].usUsagePage = HID_USAGE_PAGE_GENERIC;
    rid[0].usUsage = HID_USAGE_GENERIC_MOUSE;
    rid[0].dwFlags = RIDEV_INPUTSINK;
    rid[0].hwndTarget = main_window_;

    if (!RegisterRawInputDevices(rid, 1, sizeof(rid[0]))) {
        return false;
    }

    // Register top-level window procedure delegate to handle WM_INPUT
    raw_input_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
        [this](HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) -> std::optional<LRESULT> {
            if (message == WM_INPUT && cursor_locked_) {
                UINT dw_size = sizeof(RAWINPUT);
                static BYTE lpb[sizeof(RAWINPUT)];

                if (GetRawInputData((HRAWINPUT)lparam, RID_INPUT, lpb, &dw_size, sizeof(RAWINPUTHEADER)) != -1) {
                    RAWINPUT* raw = (RAWINPUT*)lpb;
                    if (raw->header.dwType == RIM_TYPEMOUSE) {
                        // Get relative mouse movement
                        int deltaX = raw->data.mouse.lLastX;
                        int deltaY = raw->data.mouse.lLastY;

                        // Send mouse movement to Dart layer
                        if (CanSendToFlutter()) {
                            flutter::EncodableMap move_message;
                            move_message[flutter::EncodableValue("dx")] = flutter::EncodableValue(static_cast<double>(deltaX));
                            move_message[flutter::EncodableValue("dy")] = flutter::EncodableValue(static_cast<double>(deltaY));

                            channel_->InvokeMethod("onCursorMoved",
                                std::make_unique<flutter::EncodableValue>(move_message));
                        }
                    }
                }

                // Process Raw Input
                //DefRawInputProc((PRAWINPUT*)&lparam, 1, sizeof(RAWINPUTHEADER));
                //return 0;
            }

            return std::nullopt;
        });

    cursor_owner = this;
    raw_input_registered_ = true;
    return true;
}

void HardwareSimulatorPlugin::UnsubscribeFromRawInputData() {
    if (!raw_input_registered_) {
        return;
    }

    // Unregister top-level window procedure delegate
    if (raw_input_proc_id_.has_value()) {
        registrar_->UnregisterTopLevelWindowProcDelegate(raw_input_proc_id_.value());
        raw_input_proc_id_.reset();
    }

    // Unregister raw input device
    RAWINPUTDEVICE rid[1];
    rid[0].usUsagePage = HID_USAGE_PAGE_GENERIC;
    rid[0].usUsage = HID_USAGE_GENERIC_MOUSE;
    rid[0].dwFlags = RIDEV_REMOVE;
    rid[0].hwndTarget = nullptr;
    RegisterRawInputDevices(rid, 1, sizeof(RAWINPUTDEVICE));

    cursor_owner = nullptr;
    raw_input_registered_ = false;
}

}  // namespace hardware_simulator
