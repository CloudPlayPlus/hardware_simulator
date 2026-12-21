#include <cassert>
#include <limits>
#include <utility>

#include "../input/linux_mouse_state.h"

struct RecordingMouse {
  enum MOUSE_BUTTON { LEFT, RIGHT };
  bool absolute = false;
  int x = 0, y = 0;
  std::vector<std::pair<MOUSE_BUTTON, bool>> releases;
  void move(int, int) { absolute = false; }
  void move_abs(int px, int py, int, int) {
    x = px;
    y = py;
    absolute = true;
  }
  void press(MOUSE_BUTTON) {}
  void release(MOUSE_BUTTON button) { releases.emplace_back(button, absolute); }
};

int main() {
  const std::vector<MonitorBounds> screens = {{-1280, 0, 1280, 720},
                                              {0, -120, 1920, 1080}};
  const auto first = map_monitor_point(screens, 0, -0.1, 2);
  assert(first && first->x == 0 && first->y == 839);
  assert(first->width == 3200 && first->height == 1080);
  const auto edge = map_monitor_point(screens, 1, 1, 1);
  assert(edge && edge->x == 3199 && edge->y == 1079);
  const auto mid = map_monitor_point(screens, 1, 0.5, 0.5);
  assert(mid && mid->x == 2240 && mid->y == 540);
  assert(!map_monitor_point({}, 0, 0, 0));
  assert(!map_monitor_point(screens, -1, 0, 0));
  assert(!map_monitor_point(screens, 2, 0, 0));
  assert(!map_monitor_point(screens, 0, NAN, 0));

  RecordingMouse mouse;
  LinuxMouseState<RecordingMouse> state;
  assert(state.clear(nullptr));
  state.absolute(mouse, *first);
  state.button(mouse, mouse.LEFT, true);
  state.absolute(mouse, *mid);
  state.relative(mouse, 1, 2);
  state.button(mouse, mouse.RIGHT, true);
  assert(!state.clear(nullptr));
  assert(state.clear(&mouse) && state.clear(&mouse));
  assert(mouse.releases.size() == 2);
  assert(mouse.releases[0] == std::make_pair(mouse.LEFT, true));
  assert(mouse.x == mid->x && mouse.y == mid->y);
  assert(mouse.releases[1] == std::make_pair(mouse.RIGHT, false));
  state.button(mouse, mouse.LEFT, true);
  state.absolute(mouse, *edge);
  state.button(mouse, mouse.LEFT, false);
  assert(state.clear(&mouse) && mouse.releases.size() == 3);
  assert(mouse.releases.back() == std::make_pair(mouse.LEFT, false));
  assert(logical_scroll_to_linux_wheel(80, true) == -80);
  assert(logical_scroll_to_linux_wheel(-1e100, false) == -12000);
  assert(logical_scroll_to_linux_wheel(std::numeric_limits<double>::infinity(),
                                       true) == 0);
}
