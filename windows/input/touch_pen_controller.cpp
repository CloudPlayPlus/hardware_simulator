#include "touch_pen_controller.h"
#include "input_dispatcher.h"
#include "dispatch_policy.h"
#include "mouse_injector.h"
#include "../service/desktop_service_input_client.h"
#include "../cursor/cursor_monitor.h"
#include <cmath>

namespace hardware_simulator {

constexpr auto PEN_REPEAT_INTERVAL = std::chrono::milliseconds(50);
constexpr auto PEN_HOVER_IDLE_TIMEOUT = std::chrono::milliseconds(250);
constexpr auto EDGE_TRIGGERED_POINTER_FLAGS =
    POINTER_FLAG_DOWN | POINTER_FLAG_UP | POINTER_FLAG_CANCELED | POINTER_FLAG_UPDATE;


TouchPenController::~TouchPenController() {
    destroyTouchDevice();
    destroyPenDevice();
}

bool TouchPenController::ClearPen() {
    if (!hasActivePenPointer()) return false;
    clearActivePenPointer();
    return true;
}

void TouchPenController::RefreshPen(RepeatState::Clock::time_point now) {
    if (!hasActivePenPointer()) return;
    if (hasHoverOnlyPenPointer() && now - last_pen_input_time_ >= PEN_HOVER_IDLE_TIMEOUT) {
        clearActivePenPointer();
    } else if (now - last_pen_refresh_time_ >= PEN_REPEAT_INTERVAL) {
        send_pen_input();
        last_pen_refresh_time_ = now;
    }
}

void TouchPenController::clearPenEdgeTriggeredFlags() {
    penInfo_.penInfo.pointerInfo.pointerFlags &= ~EDGE_TRIGGERED_POINTER_FLAGS;
}

bool TouchPenController::hasActivePenPointer() {
    return penInfo_.penInfo.pointerInfo.pointerFlags != POINTER_FLAG_NONE;
}

bool TouchPenController::hasHoverOnlyPenPointer() {
    auto flags = penInfo_.penInfo.pointerInfo.pointerFlags;
    return (flags & POINTER_FLAG_INRANGE) != 0 &&
        (flags & POINTER_FLAG_INCONTACT) == 0;
}

void TouchPenController::clearActivePenPointer() {
    if (!hasActivePenPointer()) {
        return;
    }

    auto& penFlags = penInfo_.penInfo.pointerInfo.pointerFlags;
    const bool wasInContact = (penFlags & POINTER_FLAG_INCONTACT) != 0;
    penFlags &= ~(POINTER_FLAG_INCONTACT | POINTER_FLAG_INRANGE);
    penFlags |= wasInContact ? POINTER_FLAG_UP : POINTER_FLAG_UPDATE;
    send_pen_input();
    clearPenEdgeTriggeredFlags();
    last_pen_input_time_ = {};
    last_pen_refresh_time_ = {};
}

void TouchPenController::recordPenInputAfterSend() {
    if (!hasActivePenPointer()) {
        last_pen_input_time_ = {};
        last_pen_refresh_time_ = {};
        return;
    }

    auto now = std::chrono::steady_clock::now();
    last_pen_input_time_ = now;
    last_pen_refresh_time_ = now;
}

bool TouchPenController::initTouchAPI() {
    HMODULE hUser32 = GetModuleHandleA("user32.dll");
    if (!hUser32) {
        return false;
    }

    fnCreateSyntheticPointerDevice = (PFN_CreateSyntheticPointerDevice)GetProcAddress(hUser32, "CreateSyntheticPointerDevice");
    fnInjectSyntheticPointerInput = (PFN_InjectSyntheticPointerInput)GetProcAddress(hUser32, "InjectSyntheticPointerInput");
    fnDestroySyntheticPointerDevice = (PFN_DestroySyntheticPointerDevice)GetProcAddress(hUser32, "DestroySyntheticPointerDevice");

    return fnCreateSyntheticPointerDevice && fnInjectSyntheticPointerInput && fnDestroySyntheticPointerDevice;
}

bool TouchPenController::createTouchDevice() {
    if (!fnCreateSyntheticPointerDevice) {
        initTouchAPI();
        if (!fnCreateSyntheticPointerDevice) {
            return false;
        }
    }

    touchDevice_ = fnCreateSyntheticPointerDevice(PT_TOUCH, ARRAYSIZE(touchInfo_), POINTER_FEEDBACK_DEFAULT);
    return touchDevice_ != nullptr;
}

void TouchPenController::destroyTouchDevice() {
    if (touchDevice_ && fnDestroySyntheticPointerDevice) {
        fnDestroySyntheticPointerDevice(touchDevice_);
        touchDevice_ = nullptr;
    }
}

bool TouchPenController::createPenDevice() {
    if (!fnCreateSyntheticPointerDevice) {
        initTouchAPI();
        if (!fnCreateSyntheticPointerDevice) {
            return false;
        }
    }

    penDevice_ = fnCreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
    return penDevice_ != nullptr;
}

void TouchPenController::destroyPenDevice() {
    if (penDevice_ && fnDestroySyntheticPointerDevice) {
        fnDestroySyntheticPointerDevice(penDevice_);
        penDevice_ = nullptr;
    }
    penInfo_ = {};
    last_pen_input_time_ = {};
    last_pen_refresh_time_ = {};
}

bool TouchPenController::sendTouchInput() {
    if (DesktopServiceInputClient::Instance().SendTouchInput(
            touchInfo_, activeTouchSlots_)) {
        return true;
    }

    if (!touchDevice_ && !createTouchDevice()) {
        return false;
    }
    if (!fnInjectSyntheticPointerInput) {
        return false;
    }

    if (fnInjectSyntheticPointerInput(touchDevice_, touchInfo_, activeTouchSlots_)) {
        return true;
    }

    return false;
}

void TouchPenController::send_touch_input() {
    SendWithDesktopRetry([this] { return sendTouchInput(); }, syncThreadDesktop);
}

bool TouchPenController::sendPenInput() {
    if (DesktopServiceInputClient::Instance().SendPenInput(penInfo_)) {
        return true;
    }

    if (!penDevice_ && !createPenDevice()) {
        return false;
    }
    if (!fnInjectSyntheticPointerInput) {
        return false;
    }

    if (fnInjectSyntheticPointerInput(penDevice_, &penInfo_, 1)) {
        return true;
    }

    return false;
}

void TouchPenController::send_pen_input() {
    SendWithDesktopRetry([this] { return sendPenInput(); }, syncThreadDesktop);
}

void TouchPenController::performTouchEvent(int screenId, double x, double y, uint32_t touchId, bool isDown, bool isRepeat) {
    std::lock_guard<std::recursive_mutex> lock(mutex_);
    UINT32 slot = 0;
    while (slot < activeTouchSlots_ &&
           touchInfo_[slot].touchInfo.pointerInfo.pointerId != touchId) ++slot;
    const bool existing = slot < activeTouchSlots_;
    if (!existing && (!isDown || isRepeat || slot == ARRAYSIZE(touchInfo_))) return;

    LONG px = 0, py = 0;
    const bool mapped = adjust_to_virtual_desktop_pixels(screenId, x, y, px, py);
    // A screen can disappear between down and up. Release at the last point.
    if (!mapped && isDown) return;
    if (!existing) {
        touchInfo_[slot] = {};
        ++activeTouchSlots_;
    }
    auto& pointer = touchInfo_[slot];
    pointer.type = PT_TOUCH;
    auto& touch = pointer.touchInfo;
    auto& info = touch.pointerInfo;
    info.pointerType = PT_TOUCH;
    info.pointerId = touchId;
    if (mapped) {
        info.ptPixelLocation = {px, py};
        touch.rcContact = {px - 10, py - 10, px + 10, py + 10};
    }
    info.pointerFlags = isDown
        ? POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT |
          (existing ? POINTER_FLAG_UPDATE : POINTER_FLAG_DOWN)
        : POINTER_FLAG_UP;
    touch.touchMask = TOUCH_MASK_CONTACTAREA | TOUCH_MASK_ORIENTATION | TOUCH_MASK_PRESSURE;
    touch.pressure = 1024;
    send_touch_input();

    // Every packet contains the whole frame. Consume edges only once, after
    // the synchronous retry has finished reading the original frame.
    if (isDown) {
        info.pointerFlags = POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_UPDATE;
        if (state_.enabled && !isRepeat) {
            state_.touches[touchId] = {true, x, y, screenId, RepeatState::Clock::now()};
        }
    } else {
        for (UINT32 i = slot + 1; i < activeTouchSlots_; ++i) touchInfo_[i - 1] = touchInfo_[i];
        touchInfo_[--activeTouchSlots_] = {};
        state_.touches.erase(touchId);
    }
}

void TouchPenController::performTouchMove(int screenId, double x, double y, uint32_t touchId) {
    std::lock_guard<std::recursive_mutex> lock(mutex_);
    for (UINT32 i = 0; i < activeTouchSlots_; ++i) {
        if (touchInfo_[i].touchInfo.pointerInfo.pointerId == touchId) {
            performTouchEvent(screenId, x, y, touchId, true);
            return;
        }
    }
}

void TouchPenController::performPenEvent(int screenId, double x, double y, bool isDown, bool hasButton, double pressure, double rotation, double tilt) {
    std::unique_lock<std::recursive_mutex> lock(mutex_);

    penInfo_.type = PT_PEN;
    auto& penInfo = penInfo_.penInfo;
    penInfo.pointerInfo.pointerType = PT_PEN;
    penInfo.pointerInfo.pointerId = 0;

    LONG out_x, out_y;
    if (!adjust_to_virtual_desktop_pixels(screenId, x, y, out_x, out_y)) return;
    penInfo.pointerInfo.ptPixelLocation.x = out_x;
    penInfo.pointerInfo.ptPixelLocation.y = out_y;

    if (isDown) {
        penInfo.pointerInfo.pointerFlags = POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_DOWN;
    } else {
        // Clear contact and range flags first, then set UP flag
        penInfo.pointerInfo.pointerFlags &= ~(POINTER_FLAG_INCONTACT | POINTER_FLAG_INRANGE);
        penInfo.pointerInfo.pointerFlags |= POINTER_FLAG_UP;
    }

    // Windows only supports a single pen button, so send all buttons as the barrel button
    if (hasButton) {
        penInfo.penFlags |= PEN_FLAG_BARREL;
    } else {
        penInfo.penFlags &= ~PEN_FLAG_BARREL;
    }

    // Default to pen tool type (not eraser)
    penInfo.penFlags &= ~PEN_FLAG_ERASER;

    penInfo.penMask = PEN_MASK_NONE;

    // Windows doesn't support hover distance, so only pass pressure when the pointer is in contact
    if ((penInfo.pointerInfo.pointerFlags & POINTER_FLAG_INCONTACT) && pressure > 0.0) {
        penInfo.penMask |= PEN_MASK_PRESSURE;
        // Convert the 0.0..1.0 double to the 0..1024 range that Windows uses
        penInfo.pressure = static_cast<UINT32>(pressure * 1024.0);
    } else {
        penInfo.pressure = 0;
    }

    if (rotation >= 0.0 && rotation <= 360.0) {
        penInfo.penMask |= PEN_MASK_ROTATION;
        penInfo.rotation = static_cast<INT32>(rotation);
    } else {
        penInfo.rotation = 0;
    }

    // We require rotation and tilt to perform the conversion to X and Y tilt angles
    if (tilt >= 0.0 && rotation >= 0.0 && rotation <= 360.0) {
        const double kPi = 3.14159265358979323846;
        auto rotationRads = rotation * (kPi / 180.0);
        auto tiltRads = tilt * (kPi / 180.0);
        auto r = std::sin(tiltRads);
        auto z = std::cos(tiltRads);

        // Convert polar coordinates into X and Y tilt angles
        penInfo.penMask |= PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
        penInfo.tiltX = static_cast<INT32>(std::atan2(std::sin(-rotationRads) * r, z) * 180.0 / kPi);
        penInfo.tiltY = static_cast<INT32>(std::atan2(std::cos(-rotationRads) * r, z) * 180.0 / kPi);
    } else {
        penInfo.tiltX = 0;
        penInfo.tiltY = 0;
    }

    send_pen_input();

    // Clear edge-triggered flags after sending, leaving IN_RANGE/IN_CONTACT
    // for the monitor thread to refresh while the pen remains active.
    clearPenEdgeTriggeredFlags();
    recordPenInputAfterSend();
    lock.unlock();
    CursorMonitor::syncNow();
}

void TouchPenController::performPenMove(int screenId, double x, double y, bool hasButton, double pressure, double rotation, double tilt) {
    std::unique_lock<std::recursive_mutex> lock(mutex_);

    if (penInfo_.penInfo.pointerInfo.pointerFlags == POINTER_FLAG_NONE) {
        return;
    }

    penInfo_.type = PT_PEN;
    auto& penInfo = penInfo_.penInfo;
    penInfo.pointerInfo.pointerType = PT_PEN;
    penInfo.pointerInfo.pointerId = 0;

    LONG out_x, out_y;
    if (!adjust_to_virtual_desktop_pixels(screenId, x, y, out_x, out_y)) return;
    penInfo.pointerInfo.ptPixelLocation.x = out_x;
    penInfo.pointerInfo.ptPixelLocation.y = out_y;

    penInfo.pointerInfo.pointerFlags = POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT | POINTER_FLAG_UPDATE;

    // Windows only supports a single pen button, so send all buttons as the barrel button
    if (hasButton) {
        penInfo.penFlags |= PEN_FLAG_BARREL;
    } else {
        penInfo.penFlags &= ~PEN_FLAG_BARREL;
    }

    penInfo.penMask = PEN_MASK_NONE;

    // Windows doesn't support hover distance, so only pass pressure when the pointer is in contact
    if (pressure > 0.0) {
        penInfo.penMask |= PEN_MASK_PRESSURE;
        // Convert the 0.0..1.0 double to the 0..1024 range that Windows uses
        penInfo.pressure = static_cast<UINT32>(pressure * 1024.0);
    } else {
        penInfo.pressure = 0;
    }

    if (rotation >= 0.0 && rotation <= 360.0) {
        penInfo.penMask |= PEN_MASK_ROTATION;
        penInfo.rotation = static_cast<INT32>(rotation);
    } else {
        penInfo.rotation = 0;
    }

    // We require rotation and tilt to perform the conversion to X and Y tilt angles
    if (tilt >= 0.0 && rotation >= 0.0 && rotation <= 360.0) {
        const double kPi = 3.14159265358979323846;
        auto rotationRads = rotation * (kPi / 180.0);
        auto tiltRads = tilt * (kPi / 180.0);
        auto r = std::sin(tiltRads);
        auto z = std::cos(tiltRads);

        // Convert polar coordinates into X and Y tilt angles
        penInfo.penMask |= PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
        penInfo.tiltX = static_cast<INT32>(std::atan2(std::sin(-rotationRads) * r, z) * 180.0 / kPi);
        penInfo.tiltY = static_cast<INT32>(std::atan2(std::cos(-rotationRads) * r, z) * 180.0 / kPi);
    } else {
        penInfo.tiltX = 0;
        penInfo.tiltY = 0;
    }

    send_pen_input();

    // Clear edge-triggered flags after sending, leaving IN_RANGE/IN_CONTACT
    // for the monitor thread to refresh while the pen remains active.
    clearPenEdgeTriggeredFlags();
    recordPenInputAfterSend();
    lock.unlock();
    CursorMonitor::syncNow();
}

void TouchPenController::performPenHover(int screenId, double x, double y) {
    std::unique_lock<std::recursive_mutex> lock(mutex_);

    penInfo_.type = PT_PEN;
    auto& penInfo = penInfo_.penInfo;
    penInfo.pointerInfo.pointerType = PT_PEN;
    penInfo.pointerInfo.pointerId = 0;

    LONG out_x, out_y;
    if (!adjust_to_virtual_desktop_pixels(screenId, x, y, out_x, out_y)) return;
    penInfo.pointerInfo.ptPixelLocation.x = out_x;
    penInfo.pointerInfo.ptPixelLocation.y = out_y;

    penInfo.pointerInfo.pointerFlags = POINTER_FLAG_INRANGE | POINTER_FLAG_UPDATE;
    penInfo.penFlags &= ~(PEN_FLAG_BARREL | PEN_FLAG_ERASER);
    penInfo.penMask = PEN_MASK_NONE;
    penInfo.pressure = 0;
    penInfo.rotation = 0;
    penInfo.tiltX = 0;
    penInfo.tiltY = 0;

    send_pen_input();

    // Keep IN_RANGE after the update edge is sent so hover can be refreshed.
    clearPenEdgeTriggeredFlags();
    recordPenInputAfterSend();
    lock.unlock();
    CursorMonitor::syncNow();
}

}  // namespace hardware_simulator
