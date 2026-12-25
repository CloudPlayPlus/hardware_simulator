#pragma once
#include <windows.h>
#include <optional>
#include <vector>

namespace hardware_simulator {

struct MonitorInfo {
    RECT rect;
    bool is_primary;
    int screen_id = -1;
};
struct MouseMappingGeometry;
struct MouseMoveTiming;
void ReadMappingDesktopName(HDESK desktop, wchar_t (&name)[256]);
std::vector<MonitorInfo> get_monitors();
void PublishMonitors(std::vector<MonitorInfo> monitors);
std::optional<RECT> MonitorRectForScreenId(const std::vector<MonitorInfo>& monitors, int screen_id);
std::optional<POINT> PointerPointForScreen(int screen_id, double x, double y);
bool adjust_to_virtual_desktop_pixels(int screen_id, double x, double y,
    LONG& out_x, LONG& out_y, MouseMappingGeometry* geometry = nullptr);
INPUT BuildMouseButton(int button, bool release);
void performMouseButton(int button, bool release);
void performMouseMoveRelative(double x, double y);
void performMouseMoveAbsl(double x, double y, int screenId, bool trace_mapping,
                          MouseMoveTiming* timing = nullptr);
void performMouseMoveToWindowPosition(double x, double y, HWND window = nullptr,
                                      ULONG_PTR extra_info = 0);
void performMouseScroll(double dx, double dy);
void performTrackpadScroll(double dx, double dy);

}  // namespace hardware_simulator
