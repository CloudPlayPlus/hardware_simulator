#include "win_input_runtime.h"
#include "input_dispatcher.h"
#include "keyboard_injector.h"
#include "mouse_injector.h"
#include "../cursor/cursor_monitor.h"
#include "../service/desktop_service_input_client.h"
#include "../display/virtual_display_control.h"

namespace hardware_simulator {

WinInputRuntime::WinInputRuntime() {
    monitor_.emplace([this] { Tick(); });
}

WinInputRuntime::~WinInputRuntime() {
    monitor_.reset();
    VirtualDisplayControl::RestoreDisplayConfiguration();
    DesktopServiceInputClient::Instance().Close();
    // pointers is destroyed afterwards, with no monitor thread running.
}

void WinInputRuntime::Tick() {
    std::lock_guard<std::recursive_mutex> lock(mutex_);
    if (!state_.enabled) return;
    const auto now = RepeatState::Clock::now();
    state_.Tick(now, [this](uint16_t code) { performKeyEvent(code, true, true); },
        [this](uint32_t id, const TouchState& t) {
            pointers.performTouchEvent(t.screenId, t.x, t.y, id, true, true);
        });
    pointers.RefreshPen(now);
}

void WinInputRuntime::SetAutoRepeatEnabled(bool enabled) {
    std::lock_guard<std::recursive_mutex> lock(mutex_);
    if (state_.enabled == enabled) return;
    state_ = {};
    state_.enabled = enabled;
}

void WinInputRuntime::performKeyEvent(uint16_t code, bool down, bool repeat) {
    std::lock_guard<std::recursive_mutex> lock(mutex_);
    auto input = BuildKeyInput(code, down);
    send_input(input);
    if (!state_.enabled || repeat) return;
    if (down) {
        state_.keys[code] = {true, RepeatState::Clock::now()};
        state_.last_key = code;
    } else {
        state_.keys.erase(code);
    }
}

void WinInputRuntime::clearAllPressedEvents() {
    std::unique_lock<std::recursive_mutex> lock(mutex_);
    state_.Release([this](uint16_t code) { performKeyEvent(code, false); },
        [this](uint32_t id, const TouchState& t) {
            pointers.performTouchEvent(t.screenId, t.x, t.y, id, false);
        });
    const bool shouldSyncCursor = pointers.ClearPen();

    // Clear mouse buttons (left and right)
    // Check if mouse buttons are currently pressed using GetAsyncKeyState
    if (GetAsyncKeyState(VK_LBUTTON) & 0x8000) {
        performMouseButton(1, true); // Left button up
    }
    if (GetAsyncKeyState(VK_RBUTTON) & 0x8000) {
        performMouseButton(3, true); // Right button up
    }
    if (GetAsyncKeyState(VK_MBUTTON) & 0x8000) {
        performMouseButton(2, true); // Middle button up
    }
    if (GetAsyncKeyState(VK_XBUTTON1) & 0x8000) {
        performMouseButton(4, true); // XButton1 up
    }
    if (GetAsyncKeyState(VK_XBUTTON2) & 0x8000) {
        performMouseButton(5, true); // XButton2 up
    }

    lock.unlock();
    if (shouldSyncCursor) {
        CursorMonitor::syncNow();
    }
}

}  // namespace hardware_simulator
