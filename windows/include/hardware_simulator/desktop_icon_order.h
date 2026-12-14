#pragma once

#include <memory>

namespace desktop_icons {
struct Snapshot;

// 在插件内分配、释放，调用方只持有不透明快照。调用线程须已初始化 COM。
#ifdef FLUTTER_PLUGIN_IMPL
#define DESKTOP_ICON_API __declspec(dllexport)
#else
#define DESKTOP_ICON_API
#endif
// 与虚拟屏操作同在平台线程调用。默认关闭，关闭时丢弃独占虚拟屏的图标快照。
DESKTOP_ICON_API void SetEnabled(bool enabled);
DESKTOP_ICON_API bool IsEnabled();
DESKTOP_ICON_API Snapshot* CaptureOrder();
DESKTOP_ICON_API void FreeOrder(Snapshot* snapshot);
DESKTOP_ICON_API void RestoreOrder(const Snapshot* before, const Snapshot* original = nullptr);
#undef DESKTOP_ICON_API

struct ReleaseOrder {
    void operator()(Snapshot* snapshot) const { FreeOrder(snapshot); }
};
using Order = std::unique_ptr<Snapshot, ReleaseOrder>;
}  // namespace desktop_icons
