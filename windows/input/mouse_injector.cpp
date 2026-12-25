#include "mouse_injector.h"
#include "mouse_move_timing.h"
#include "input_dispatcher.h"
#include "../capture/SmartKeyboardBlocker.h"
#include "../cpp_log_shim.h"
#include "pointer_coordinates.h"
#include "trackpad_scroll_accumulator.h"
#include <algorithm>
#include <cmath>
#include <mutex>
#include <sstream>

namespace hardware_simulator {

namespace {
std::mutex monitors_mutex;
std::vector<MonitorInfo> monitor_snapshot;
}

void PublishMonitors(std::vector<MonitorInfo> monitors) {
    std::lock_guard<std::mutex> lock(monitors_mutex);
    monitor_snapshot = std::move(monitors);
}

std::vector<MonitorInfo> get_monitors() {
    std::lock_guard<std::mutex> lock(monitors_mutex);
    return monitor_snapshot;
}

struct MouseMappingGeometry {
    std::optional<RECT> monitor;
    POINT target{};
    POINT origin{};
    int width = 0;
    int height = 0;
};

#if defined(CPP_LOG_AVAILABLE)
void ReadMappingDesktopName(HDESK desktop, wchar_t (&name)[256]) {
    DWORD needed = 0;
    if (!desktop || !GetUserObjectInformationW(
            desktop, UOI_NAME, name, sizeof(name), &needed)) {
        wcscpy_s(name, L"unavailable");
    }
}

const char* MappingThreadDpiMode() {
    const auto user32 = GetModuleHandleW(L"user32.dll");
    using GetContext = DPI_AWARENESS_CONTEXT(WINAPI*)();
    using Equal = BOOL(WINAPI*)(DPI_AWARENESS_CONTEXT, DPI_AWARENESS_CONTEXT);
    static const auto get_context = reinterpret_cast<GetContext>(
        GetProcAddress(user32, "GetThreadDpiAwarenessContext"));
    static const auto equal = reinterpret_cast<Equal>(
        GetProcAddress(user32, "AreDpiAwarenessContextsEqual"));
    if (!get_context || !equal) return "unknown";
    const auto context = get_context();
    if (equal(context, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)) return "per-monitor-v2";
    if (equal(context, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE)) return "per-monitor";
    if (equal(context, DPI_AWARENESS_CONTEXT_SYSTEM_AWARE)) return "system";
    if (equal(context, DPI_AWARENESS_CONTEXT_UNAWARE)) return "unaware";
    return "other";
}

void TraceMouseMapping(int screen_id, double x, double y,
                       bool mapped, LONG absolute_x, LONG absolute_y, const char* route,
                       const MouseMappingGeometry& geometry) {
    static thread_local ULONGLONG next_log = 0;
    static thread_local unsigned long long samples = 0;
    ++samples;
    const auto now = GetTickCount64();
    if (now < next_log) return;
    next_log = now + 1000;
    const auto monitors = get_monitors();
    const RECT cached = geometry.monitor.value_or(RECT{});
    std::ostringstream snapshot;
    for (const auto& monitor : monitors) {
        snapshot << monitor.screen_id << ':' << monitor.rect.left << ','
                 << monitor.rect.top << ',' << monitor.rect.right << ','
                 << monitor.rect.bottom << ';';
    }
    // 只在诊断采样时观测实时枚举；不替换输入使用的缓存或路由。
    DISPLAY_DEVICEW device{};
    device.cb = sizeof(device);
    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    const bool device_ok = screen_id >= 0 &&
        EnumDisplayDevicesW(nullptr, static_cast<DWORD>(screen_id), &device, 0);
    const bool mode_ok = device_ok &&
        EnumDisplaySettingsW(device.DeviceName, ENUM_CURRENT_SETTINGS, &mode);
    wchar_t thread_name[256]{}, input_name[256]{};
    ReadMappingDesktopName(GetThreadDesktop(GetCurrentThreadId()), thread_name);
    const auto input = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
    const DWORD desktop_error = input ? 0 : GetLastError();
    ReadMappingDesktopName(input, input_name);
    if (input) CloseDesktop(input);
    DWORD session = 0;
    ProcessIdToSessionId(GetCurrentProcessId(), &session);
    CPPLOG_INFO("INPUT_MAPPING",
        "stage=native.map pid=%lu tid=%lu session=%lu raw=%d local=%.5f,%.5f "
        "mapped=%d absolute=%ld,%ld cachedFound=%d cached=%ld,%ld,%ld,%ld snapshot=%s "
        "liveDevice=%ls liveFlags=0x%lx liveMode=%d live=%ld,%ld,%lu,%lu "
        "dpiMode=%s targetPx=%ld,%ld route=%s virtual=%d,%d,%d,%d threadDesktop=%ls inputDesktop=%ls desktopError=%lu samples=%llu",
        GetCurrentProcessId(), GetCurrentThreadId(), session, screen_id, x, y,
        mapped, absolute_x, absolute_y, geometry.monitor.has_value(), cached.left, cached.top,
        cached.right, cached.bottom, snapshot.str().c_str(), device.DeviceName, device.StateFlags,
        mode_ok, mode.dmPosition.x, mode.dmPosition.y, mode.dmPelsWidth,
        mode.dmPelsHeight, MappingThreadDpiMode(), geometry.target.x,
        geometry.target.y, route, static_cast<int>(geometry.origin.x),
        static_cast<int>(geometry.origin.y), geometry.width, geometry.height, thread_name, input_name,
        desktop_error, samples);
    samples = 0;
}
#endif
// Dart normalizes platform-specific scroll magnitudes. The native adapter only
// converts the logical page direction and clamps it to a safe Win32 range.
constexpr double kMaxWindowsWheelDistance =
    static_cast<double>(WHEEL_DELTA) * 100.0;
int logicalScrollToWindowsWheel(double logical_distance, bool invert) {
  if (!std::isfinite(logical_distance)) {
    return 0;
  }
  const double direction = invert ? -1.0 : 1.0;
  const double scaled = logical_distance * direction;
  const double clamped = (std::clamp)(
      scaled, -kMaxWindowsWheelDistance, kMaxWindowsWheelDistance);
  return static_cast<int>(std::lround(clamped));
}

bool adjust_to_screen(
    int screen_index,
    double x_percent,
    double y_percent,
    LONG& out_x,
    LONG& out_y, MouseMappingGeometry* geometry = nullptr);

std::optional<RECT> MonitorRectForScreenId(
    const std::vector<MonitorInfo>& monitors,
    int screen_id) {
  const auto monitor = std::find_if(
      monitors.begin(), monitors.end(), [screen_id](const MonitorInfo& info) {
        return info.screen_id == screen_id;
      });
  return monitor == monitors.end() ? std::nullopt
                                   : std::optional<RECT>(monitor->rect);
}

std::optional<POINT> PointerPointForScreen(
    int screen_id,
    double x,
    double y) {
  LONG point_x = 0;
  LONG point_y = 0;
  if (!adjust_to_screen(screen_id, x, y, point_x, point_y)) {
    return std::nullopt;
  }
  return POINT{point_x, point_y};
}

bool adjust_to_virtual_desktop_pixels(int screen_id, double x_percent, double y_percent,
                                 LONG& out_x, LONG& out_y, MouseMappingGeometry* geometry) {
    if (!adjust_to_screen(screen_id, x_percent, y_percent, out_x, out_y, geometry)) {
        return false;
    }
    const POINT origin{GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN)};
    if (geometry) {
        geometry->target = {out_x, out_y};
        geometry->origin = origin;
    }
    const auto point = PointRelativeToVirtualDesktop(POINT{out_x, out_y}, origin);
    out_x = point.x;
    out_y = point.y;
    return true;
}

bool adjust_to_virtual_desktop(int screen_id, double x_percent, double y_percent, LONG& out_x, LONG& out_y, MouseMappingGeometry* geometry) {
    // 与触摸/笔共用屏幕映射和原点转换，鼠标仅额外转换到 0..65535。
    if (!adjust_to_virtual_desktop_pixels(screen_id, x_percent, y_percent, out_x, out_y, geometry)) {
        return false;
    }
    const int virtual_width =
        (std::max)(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
    const int virtual_height =
        (std::max)(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));
    if (geometry) {
        geometry->width = virtual_width;
        geometry->height = virtual_height;
    }
    out_x = MulDiv(
        out_x, 65535, (std::max)(1, virtual_width - 1));
    out_y = MulDiv(
        out_y, 65535, (std::max)(1, virtual_height - 1));
    return true;
}

bool adjust_to_screen(int screen_id, double x_percent, double y_percent, LONG& out_x, LONG& out_y, MouseMappingGeometry* geometry) {
    auto monitors = get_monitors();
    const auto monitor_rect = MonitorRectForScreenId(monitors, screen_id);
    if (geometry) geometry->monitor = monitor_rect;
    if (!monitor_rect.has_value()) {
        out_x = out_y = 0;
        return false;
    }

    const auto point = NormalizedPointOnMonitor(
        *monitor_rect, x_percent, y_percent);
    if (!point.has_value()) {
        out_x = out_y = 0;
        return false;
    }
    out_x = point->x;
    out_y = point->y;
    return true;
}

INPUT BuildMouseButton(int button, bool release) {

    INPUT i{};

    i.type = INPUT_MOUSE;
    auto& mi = i.mi;

    if (button == 1) {
        mi.dwFlags = release ? MOUSEEVENTF_LEFTUP : MOUSEEVENTF_LEFTDOWN;
    }
    else if (button == 2) {
        mi.dwFlags = release ? MOUSEEVENTF_MIDDLEUP : MOUSEEVENTF_MIDDLEDOWN;
    }
    else if (button == 3) {
        mi.dwFlags = release ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_RIGHTDOWN;
    }
    else if (button == 4) {
        mi.dwFlags = release ? MOUSEEVENTF_XUP : MOUSEEVENTF_XDOWN;
        mi.mouseData = XBUTTON1;
    }
    else {
        mi.dwFlags = release ? MOUSEEVENTF_XUP : MOUSEEVENTF_XDOWN;
        mi.mouseData = XBUTTON2;
    }

    return i;
}

void performMouseButton(int button, bool release) {
    auto i = BuildMouseButton(button, release);
    send_input(i);
}
void performMouseMoveRelative(double x,double y){
    INPUT i {};

    i.type = INPUT_MOUSE;
    auto &mi = i.mi;

    mi.dwFlags = MOUSEEVENTF_MOVE;
    mi.dx = static_cast<LONG>(x);
    mi.dy = static_cast<LONG>(y);

    send_input(i);
}

void performMouseMoveAbsl(double x, double y, int screenId, bool trace_mapping,
                          MouseMoveTiming* timing) {
    INPUT i {};

    i.type = INPUT_MOUSE;
    auto &mi = i.mi;

    LONG newx = 0, newy = 0;


    mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE |
                 MOUSEEVENTF_VIRTUALDESK;
#if defined(CPP_INPUT_MAPPING_DIAGNOSTICS)
    trace_mapping = true;  // Preserve explicit developer diagnostic builds.
#endif
    MouseMappingGeometry geometry;
    const auto map_start = timing ? MouseMoveTiming::NowUs() : 0;
    const bool mapped = adjust_to_virtual_desktop(screenId, x, y, newx, newy,
                                                  trace_mapping ? &geometry : nullptr);
    if (timing) timing->map_us = MouseMoveTiming::NowUs() - map_start;
    const char* route = "unmapped";
    if (mapped) {
        mi.dx = newx;
        mi.dy = newy;
        switch (send_input(i, timing)) {
            case DispatchResult::queued: route = "queued"; break;
            case DispatchResult::local: route = "local"; break;
            case DispatchResult::failed: route = "failed"; break;
        }
    }
    if (timing) timing->route = route;
#if defined(CPP_LOG_AVAILABLE)
    if (trace_mapping) {
        const auto sample_start = timing ? MouseMoveTiming::NowUs() : 0;
        TraceMouseMapping(screenId, x, y, mapped, newx, newy, route, geometry);
        if (timing) timing->sample_us = MouseMoveTiming::NowUs() - sample_start;
    }
#endif
}

void performMouseMoveToWindowPosition(
    double percentx,
    double percenty,
    HWND target_window,
    ULONG_PTR extra_info) {
    //if (!SmartKeyboardBlocker::IsTargetWindowActive()) return;

    INPUT i{};

    i.type = INPUT_MOUSE;
    auto& mi = i.mi;

    // Get the current window handle (Flutter window)
    HWND hwnd = target_window != nullptr
        ? target_window
        : SmartKeyboardBlocker::target_window_;  // GetForegroundWindow();
    if (!hwnd) return;

    // Get client area rectangle (excluding title bar and borders)
    RECT clientRect;
    if (!GetClientRect(hwnd, &clientRect)) return;

    // Calculate the actual client area position on screen
    POINT clientTopLeft = {0, 0};
    if (!ClientToScreen(hwnd, &clientTopLeft)) return;

    // Calculate target position based on percentages
    const double clamped_x = (std::clamp)(percentx, 0.0, 1.0);
    const double clamped_y = (std::clamp)(percenty, 0.0, 1.0);
    const int client_width =
        (std::max)(1L, clientRect.right - clientRect.left);
    const int client_height =
        (std::max)(1L, clientRect.bottom - clientRect.top);
    const int targetX = clientTopLeft.x +
        static_cast<int>(std::lround(clamped_x * (client_width - 1)));
    const int targetY = clientTopLeft.y +
        static_cast<int>(std::lround(clamped_y * (client_height - 1)));

    // Convert to absolute virtual-desktop coordinates (0-65535 range).
    const int virtual_x = GetSystemMetrics(SM_XVIRTUALSCREEN);
    const int virtual_y = GetSystemMetrics(SM_YVIRTUALSCREEN);
    const int virtual_width =
        (std::max)(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
    const int virtual_height =
        (std::max)(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));

    mi.dwFlags =
        MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE |
        MOUSEEVENTF_VIRTUALDESK;
    mi.dx =
        MulDiv(targetX - virtual_x, 65535, (std::max)(1, virtual_width - 1));
    mi.dy =
        MulDiv(targetY - virtual_y, 65535, (std::max)(1, virtual_height - 1));
    mi.dwExtraInfo = extra_info;

    send_input(i);
}

void scroll(int distance) {
    INPUT i{};

    i.type = INPUT_MOUSE;
    auto& mi = i.mi;

    mi.dwFlags = MOUSEEVENTF_WHEEL;
    mi.mouseData = distance;

    send_input(i);
}

void hscroll(int distance) {
    INPUT i{};

    i.type = INPUT_MOUSE;
    auto& mi = i.mi;

    mi.dwFlags = MOUSEEVENTF_HWHEEL;
    mi.mouseData = distance;

    send_input(i);
}

void performMouseScroll(double dx, double dy) {
    // RD_MOUSE_SCROLL uses logical page direction: +x right, +y down.
    // Win32 horizontal wheel uses the same sign, while vertical wheel uses
    // the physical wheel direction (+ is forward/page-up), so y is inverted.
    const int horizontal_distance = logicalScrollToWindowsWheel(dx, false);
    const int vertical_distance = logicalScrollToWindowsWheel(dy, true);

    if (horizontal_distance != 0) {
        hscroll(horizontal_distance);
    }
    if (vertical_distance != 0) {
        scroll(vertical_distance);
    }
}

void performTrackpadScroll(double dx, double dy) {
    // Windows 10 has no public precision-touchpad injection API. Replay each
    // native trackpad frame as an ordinary high-resolution wheel event. The
    // legacy API is integral, so each axis carries its fractional wheel-unit
    // remainder forward. Cross-platform magnitude scaling belongs to Dart.
    thread_local TrackpadScrollAccumulator horizontal_accumulator(
        kMaxWindowsWheelDistance);
    thread_local TrackpadScrollAccumulator vertical_accumulator(
        kMaxWindowsWheelDistance);
    const int horizontal_distance =
        horizontal_accumulator.Convert(dx, false);
    const int vertical_distance =
        vertical_accumulator.Convert(dy, true);

    if (horizontal_distance != 0) {
        hscroll(horizontal_distance);
    }
    if (vertical_distance != 0) {
        scroll(vertical_distance);
    }
}

}  // namespace hardware_simulator
