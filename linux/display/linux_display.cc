#include "linux_display.h"

#include <X11/Xlib.h>
#include <X11/extensions/Xrandr.h>

namespace {
class XDisplay {
 public:
  XDisplay() : display_(XOpenDisplay(nullptr)) {}
  ~XDisplay() {
    if (display_ != nullptr) {
      XCloseDisplay(display_);
    }
  }

  XDisplay(const XDisplay&) = delete;
  XDisplay& operator=(const XDisplay&) = delete;

  Display* get() const { return display_; }

 private:
  Display* display_;
};

std::vector<MonitorBounds> get_monitors(Display* display) {
  std::vector<MonitorBounds> monitors;
  Window root = DefaultRootWindow(display);
  int monitor_count = 0;
  XRRMonitorInfo* xrr_monitors =
      XRRGetMonitors(display, root, True, &monitor_count);
  if (xrr_monitors != nullptr) {
    for (int i = 0; i < monitor_count; ++i) {
      if (xrr_monitors[i].noutput <= 0) {
        continue;
      }
      monitors.push_back({xrr_monitors[i].x, xrr_monitors[i].y,
                          xrr_monitors[i].width, xrr_monitors[i].height});
    }
    XRRFreeMonitors(xrr_monitors);
  }

  if (monitors.empty()) {
    int screen = DefaultScreen(display);
    monitors.push_back(
        {0, 0, DisplayWidth(display, screen), DisplayHeight(display, screen)});
  }
  return monitors;
}

}  // namespace

std::vector<MonitorBounds> linux_monitors() {
  XDisplay display;
  if (!display.get()) return {};
  return get_monitors(display.get());
}

bool linux_pointer_position(int* x, int* y) {
  XDisplay display;
  Window root, child;
  int wx, wy;
  unsigned int mask;
  return display.get() &&
         XQueryPointer(display.get(), DefaultRootWindow(display.get()), &root,
                       &child, x, y, &wx, &wy, &mask);
}

struct LinuxMonitorCache::State {
  XDisplay display;
  std::vector<MonitorBounds> monitors;

  State() {
    auto* connection = display.get();
    if (!connection) return;
    int event_base, error_base;
    if (XRRQueryExtension(connection, &event_base, &error_base)) {
      XRRSelectInput(connection, DefaultRootWindow(connection),
                     RRScreenChangeNotifyMask | RRCrtcChangeNotifyMask |
                         RROutputChangeNotifyMask | RRResourceChangeNotifyMask);
    }
    monitors = get_monitors(connection);
  }
};

LinuxMonitorCache::LinuxMonitorCache() = default;
LinuxMonitorCache::~LinuxMonitorCache() = default;

std::optional<MonitorBounds> LinuxMonitorCache::map(int screen, double x,
                                                   double y) {
  if (!state_) state_ = std::make_unique<State>();
  auto* connection = state_->display.get();
  if (!connection) return std::nullopt;

  if (XPending(connection)) {
    while (XEventsQueued(connection, QueuedAlready)) {
      XEvent event;
      XNextEvent(connection, &event);
      XRRUpdateConfiguration(&event);
    }
    state_->monitors = get_monitors(connection);
  }
  return map_monitor_point(state_->monitors, screen, x, y);
}
