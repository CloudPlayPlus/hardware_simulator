#pragma once
#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>
#include <vector>

struct MonitorBounds {
  int x;
  int y;
  int width;
  int height;
};

inline MonitorBounds get_root_bounds(
    const std::vector<MonitorBounds>& monitors) {
  if (monitors.empty()) {
    return {0, 0, 1, 1};
  }
  int left = monitors.front().x;
  int top = monitors.front().y;
  int right = monitors.front().x + monitors.front().width;
  int bottom = monitors.front().y + monitors.front().height;
  for (const auto& monitor : monitors) {
    left = std::min(left, monitor.x);
    top = std::min(top, monitor.y);
    right = std::max(right, monitor.x + monitor.width);
    bottom = std::max(bottom, monitor.y + monitor.height);
  }
  return {left, top, std::max(1, right - left), std::max(1, bottom - top)};
}

inline std::optional<MonitorBounds> map_monitor_point(
    const std::vector<MonitorBounds>& monitors, int screen_id, double x,
    double y) {
  if (screen_id < 0 || screen_id >= static_cast<int>(monitors.size()) ||
      !std::isfinite(x) || !std::isfinite(y))
    return std::nullopt;
  const auto root = get_root_bounds(monitors);
  const auto& monitor = monitors[screen_id];
  x = std::max(0.0, std::min(1.0, x));
  y = std::max(0.0, std::min(1.0, y));
  int target_x = monitor.x - root.x +
                 static_cast<int>(std::round(x * (monitor.width - 1)));
  int target_y = monitor.y - root.y +
                 static_cast<int>(std::round(y * (monitor.height - 1)));
  return MonitorBounds{target_x, target_y, root.width, root.height};
}

// An empty list indicates that X11 is unavailable.
std::vector<MonitorBounds> linux_monitors();
bool linux_pointer_position(int* x, int* y);

// 只在输入工作线程访问。用 RandR 通知刷新同一套监视器映射。
class LinuxMonitorCache {
 public:
  LinuxMonitorCache();
  ~LinuxMonitorCache();
  std::optional<MonitorBounds> map(int screen, double x, double y);

 private:
  struct State;
  std::unique_ptr<State> state_;
};
