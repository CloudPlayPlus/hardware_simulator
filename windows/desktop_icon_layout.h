#pragma once

#include <windows.h>
#include <array>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace desktop_icons {
using WorkAreas = std::map<std::wstring, std::array<LONG, 4>>;
struct Icon {
    std::wstring key;
    POINT position;
};

// 读取位置与写入位置都在登录用户的 Explorer 桌面视图内完成。
struct Snapshot {
    std::vector<Icon> ordered;
    WorkAreas areas;
    POINT spacing{};
    std::function<bool()> original_layout_active;
    int applied_width = 0;
    int applied_height = 0;
};

Snapshot Capture();
void Reflow(Snapshot& saved, int width, int height, const std::function<bool()>& target_active);
void Restore(Snapshot& saved);
}  // namespace desktop_icons
