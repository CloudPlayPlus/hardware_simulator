#pragma once

#include "cursor_monitor.h"
#include <optional>

inline std::optional<int> ReadCursorVisibilitySnapshot(
    decltype(&GetCursorInfo) read_cursor_info = &GetCursorInfo) {
    CURSORINFO info{};
    info.cbSize = sizeof(info);
    if (!read_cursor_info(&info)) return std::nullopt;
    if (info.flags & CURSOR_SUPPRESSED) return CPP_CURSOR_TOUCH_SUPPRESSED;
    return (info.flags & CURSOR_SHOWING) ? CPP_CURSOR_VISIBLE : CPP_CURSOR_INVISIBLE;
}
