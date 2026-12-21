#include "../cursor/cursor_visibility_snapshot.h"

#include <stdexcept>

#define CHECK(value) do { if (!(value)) throw std::runtime_error(#value); } while (0)

namespace {
bool readable = true;
DWORD flags = 0;

BOOL WINAPI ReadCursorInfo(PCURSORINFO info) {
  CHECK(info->cbSize == sizeof(CURSORINFO));
  if (!readable) return FALSE;
  info->flags = flags;
  return TRUE;
}
}  // namespace

int main() {
  // 游戏主动隐藏时仍允许桌面 Viewer 锁鼠标。
  CHECK(ReadCursorVisibilitySnapshot(ReadCursorInfo) == CPP_CURSOR_INVISIBLE);
  // 上一会话用过触摸或笔，新订阅应拿到独立的触摸抑制状态。
  flags = CURSOR_SUPPRESSED;
  CHECK(ReadCursorVisibilitySnapshot(ReadCursorInfo) == CPP_CURSOR_TOUCH_SUPPRESSED);
  flags = 0;
  CHECK(ReadCursorVisibilitySnapshot(ReadCursorInfo) == CPP_CURSOR_INVISIBLE);

  // 断线期间恢复可见，新订阅读取当前状态，不能沿用旧隐藏值。
  flags = CURSOR_SHOWING;
  CHECK(ReadCursorVisibilitySnapshot(ReadCursorInfo) == CPP_CURSOR_VISIBLE);
  readable = false;
  CHECK(!ReadCursorVisibilitySnapshot(ReadCursorInfo).has_value());
  readable = true;
  CHECK(ReadCursorVisibilitySnapshot(ReadCursorInfo) == CPP_CURSOR_VISIBLE);
}
