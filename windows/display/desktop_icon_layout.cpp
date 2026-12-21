#define STRICT_TYPED_ITEMIDS
#include "desktop_icon_layout.h"
#include "../include/hardware_simulator/desktop_icon_order.h"
#include "../input/input_desktop_operation.h"
#include "../cpp_log_shim.h"
#include <shlobj.h>
#include <shlguid.h>
#include <exdisp.h>
#include <wrl/client.h>
#include <algorithm>
#include <map>
#include <memory>
#include <set>

namespace desktop_icons {
namespace {
using Microsoft::WRL::ComPtr;
struct TaskFree {
    void operator()(void* value) const { CoTaskMemFree(value); }
};
using Child = std::unique_ptr<ITEMID_CHILD, TaskFree>;

HRESULT OpenDesktop(ComPtr<IFolderView>& folder) {
    ComPtr<IShellWindows> windows;
    HRESULT hr = CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_LOCAL_SERVER,
                                  IID_PPV_ARGS(&windows));
    if (FAILED(hr)) return hr;
    VARIANT location{}, empty{};
    location.vt = VT_I4;
    location.lVal = CSIDL_DESKTOP;
    long window = 0;
    ComPtr<IDispatch> dispatch;
    hr = windows->FindWindowSW(&location, &empty, SWC_DESKTOP, &window, SWFO_NEEDDISPATCH, &dispatch);
    if (hr != S_OK || !dispatch) return FAILED(hr) ? hr : E_HANDLE;
    ComPtr<IServiceProvider> services;
    ComPtr<IShellBrowser> browser;
    ComPtr<IShellView> view;
    if (FAILED(hr = dispatch.As(&services)) ||
        FAILED(hr = services->QueryService(SID_STopLevelBrowser, IID_PPV_ARGS(&browser))) ||
        FAILED(hr = browser->QueryActiveShellView(&view))) return hr;
    return view.As(&folder);
}

struct Item {
    Child child;
    POINT position;
};

BOOL CALLBACK CollectWorkArea(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
    MONITORINFOEXW info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(monitor, &info)) return FALSE;
    auto& areas = *reinterpret_cast<WorkAreas*>(data);
    const auto& r = info.rcWork;
    areas[info.szDevice] = {r.left, r.top, r.right, r.bottom};
    return TRUE;
}

struct Desktop {
    ComPtr<IFolderView> view;
    POINT spacing{};
    RECT work{};
    WorkAreas areas;
    std::map<std::wstring, Item> items;

    HRESULT Read(bool read_areas = false) {
        HRESULT hr = OpenDesktop(view);
        if (FAILED(hr)) return hr;
        hr = view->GetAutoArrange();
        if (hr != S_FALSE) return hr == S_OK ? HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED) : hr;
        if (view->GetSpacing(&spacing) != S_OK || spacing.x <= 0 || spacing.y <= 0)
            return E_UNEXPECTED;
        ComPtr<IShellView> shell_view;
        HWND hwnd = nullptr;
        MONITORINFO monitor{};
        monitor.cbSize = sizeof(monitor);
        if (FAILED(hr = view.As(&shell_view)) || FAILED(hr = shell_view->GetWindow(&hwnd))) return hr;
        if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTOPRIMARY), &monitor)) return E_HANDLE;
        work = monitor.rcWork;
        MapWindowPoints(nullptr, hwnd, reinterpret_cast<POINT*>(&work), 2);
        if (read_areas && (!EnumDisplayMonitors(nullptr, nullptr, CollectWorkArea,
                reinterpret_cast<LPARAM>(&areas)) || areas.empty())) return E_HANDLE;
        ComPtr<IShellFolder> folder;
        ComPtr<IEnumIDList> list;
        if (FAILED(hr = view->GetFolder(IID_PPV_ARGS(&folder))) ||
            FAILED(hr = view->Items(SVGIO_ALLVIEW, IID_PPV_ARGS(&list)))) return hr;
        for (;;) {
            PITEMID_CHILD raw = nullptr;
            hr = list->Next(1, &raw, nullptr);
            Child child(raw);
            if (hr == S_FALSE) return S_OK;
            if (FAILED(hr)) return hr;
            ComPtr<IShellItem> item;
            PWSTR name = nullptr;
            POINT pos{};
            if (FAILED(hr = SHCreateItemWithParent(nullptr, folder.Get(), raw, IID_PPV_ARGS(&item))) ||
                FAILED(hr = view->GetItemPosition(raw, &pos)) ||
                FAILED(hr = item->GetDisplayName(SIGDN_DESKTOPABSOLUTEPARSING, &name))) return hr;
            std::unique_ptr<wchar_t, TaskFree> release(name);
            if (!items.emplace(name, Item{std::move(child), pos}).second) return E_UNEXPECTED;
        }
    }
};

bool SamePoint(POINT a, POINT b) { return a.x == b.x && a.y == b.y; }

// 桌面图标按列阅读。半格以内的水平偏移仍归到同一列，支持未勾选对齐网格的桌面。
std::vector<Icon> Ordered(const Desktop& desktop) {
    std::vector<Icon> result;
    for (const auto& item : desktop.items) result.push_back({item.first, item.second.position});
    std::stable_sort(result.begin(), result.end(), [](const auto& a, const auto& b) {
        return a.position.x < b.position.x;
    });
    for (auto col = result.begin(); col != result.end();) {
        auto end = std::find_if(col, result.end(), [&](const auto& entry) {
            return entry.position.x - col->position.x > desktop.spacing.x / 2;
        });
        std::stable_sort(col, end, [](const auto& a, const auto& b) {
            return a.position.y < b.position.y;
        });
        col = end;
    }
    return result;
}

// Explorer 的图标坐标在每个网格内有相同的边距。取最常见的偏移，
// 单独拖离网格的图标不会决定整张桌面的起点。
LONG GridInset(const std::map<LONG, size_t>& counts) {
    if (counts.empty()) return 0;
    return std::max_element(counts.begin(), counts.end(), [](const auto& a, const auto& b) {
        return a.second < b.second;
    })->first;
}

std::vector<Icon> Plan(const std::vector<Icon>& original, const Desktop& current, bool restore) {
    std::vector<Icon> plan;
    std::set<std::wstring> known;
    for (const auto& entry : original) {
        if (current.items.count(entry.key)) {
            plan.push_back(entry);
            known.insert(entry.key);
        }
    }
    if (restore) return plan;
    const auto slots = Ordered(current);
    for (const auto& entry : slots) {
        if (!known.count(entry.key)) plan.push_back(entry);
    }
    const LONG dx = current.spacing.x, dy = current.spacing.y;
    const LONG rows = (current.work.bottom - current.work.top) / dy;
    const LONG cols = (current.work.right - current.work.left) / dx;
    if (rows <= 0 || cols <= 0 || plan.size() > static_cast<size_t>(rows) * cols) return {};
    std::map<LONG, size_t> x_insets, y_insets;
    for (const auto& slot : slots) {
        if (!PtInRect(&current.work, slot.position)) continue;
        ++x_insets[(slot.position.x - current.work.left) % dx];
        ++y_insets[(slot.position.y - current.work.top) % dy];
    }
    const LONG left = current.work.left + GridInset(x_insets);
    const LONG top = current.work.top + GridInset(y_insets);
    for (size_t i = 0; i < plan.size(); ++i)
        plan[i].position = {left + static_cast<LONG>(i / rows) * dx,
                            top + static_cast<LONG>(i % rows) * dy};
    return plan;
}

bool SamePlan(const std::vector<Icon>& a, const std::vector<Icon>& b) {
    return a.size() == b.size() && std::equal(a.begin(), a.end(), b.begin(),
        [](const auto& x, const auto& y) { return x.key == y.key && SamePoint(x.position, y.position); });
}

// 普通模式切换保留 Explorer 为当前工作区分配的槽位，不用独占屏的单屏紧凑布局。
std::vector<Icon> OrderPlan(const Snapshot& before, const Desktop& current, const Snapshot* original) {
    if (before.areas.size() != current.areas.size()) return {};
    for (const auto& area : before.areas)
        if (!current.areas.count(area.first)) return {};

    auto plan = Plan(before.ordered, current, true);
    std::set<std::wstring> known;
    for (const auto& icon : plan) known.insert(icon.key);
    if (original && original->areas == current.areas && SamePoint(original->spacing, current.spacing)) {
        auto exact = Plan(original->ordered, current, true);
        // 如果有新文件占用了原位置，继续按现有槽位排列，避免图标重叠。
        std::set<std::wstring> returning;
        for (const auto& icon : exact) returning.insert(icon.key);
        bool conflict = false;
        for (const auto& item : current.items) {
            if (returning.count(item.first)) continue;
            // 未对齐网格时，新文件可能只偏移了几个像素。用当前图标间距判断占位范围。
            const POINT p = item.second.position;
            if (std::any_of(exact.begin(), exact.end(), [&](const Icon& icon) {
                return std::abs(p.x - icon.position.x) < current.spacing.x &&
                       std::abs(p.y - icon.position.y) < current.spacing.y;
            })) {
                conflict = true;
                break;
            }
        }
        auto next = exact.begin();
        for (const auto& icon : plan) {
            if (!returning.count(icon.key)) continue;
            if (next->key != icon.key) { conflict = true; break; }
            ++next;
        }
        if (!conflict && next == exact.end()) return exact;
    }
    size_t i = 0;
    for (const auto& slot : Ordered(current))
        if (known.count(slot.key)) plan[i++].position = slot.position;
    return plan;
}

bool Position(const Snapshot& saved, bool restore, const std::function<bool()>& ready,
              const Snapshot* original = nullptr) {
    const bool order_only = !saved.areas.empty();
    const char* phase = order_only ? "order" : restore ? "restore" : "reflow";
    (void)phase;
    std::vector<Icon> plan, previous_view;
    RECT previous_work{};
    WorkAreas previous_areas;
    POINT previous_spacing{};
    HRESULT hr = S_FALSE;
    bool wrote = false;
    for (int attempt = 0; attempt < 8; ++attempt) {
        if (attempt || order_only) Sleep(150);
        if (!ready()) { plan.clear(); previous_view.clear(); continue; }
        Desktop desktop;
        hr = desktop.Read(order_only);
        if (FAILED(hr)) break;
        auto observed = Ordered(desktop);
        const bool geometry_changed = !EqualRect(&previous_work, &desktop.work) ||
                                      previous_areas != desktop.areas ||
                                      !SamePoint(previous_spacing, desktop.spacing);
        if (geometry_changed || (!restore && plan.size() != desktop.items.size()) ||
            std::any_of(plan.begin(), plan.end(), [&](const auto& icon) { return !desktop.items.count(icon.key); })) {
            plan.clear();
        }
        if (geometry_changed || !SamePlan(previous_view, observed)) {
            previous_work = desktop.work;
            previous_areas = desktop.areas;
            previous_spacing = desktop.spacing;
            previous_view = std::move(observed);
            continue;
        }
        if (plan.empty()) {
            plan = order_only ? OrderPlan(saved, desktop, original) : Plan(saved.ordered, desktop, restore);
            if (order_only && plan.empty()) return false;
            if (plan.empty()) {
                CPPLOG_WARN("VDD_ICONS", "%s no fitting layout items=%zu work=%ldx%ld spacing=%ldx%ld",
                    phase, desktop.items.size(), desktop.work.right - desktop.work.left,
                    desktop.work.bottom - desktop.work.top, desktop.spacing.x, desktop.spacing.y);
                continue;
            }
            if (!restore) CPPLOG_INFO("VDD_ICONS", "compact grid items=%zu first=(%ld,%ld) rows=%ld spacing=%ldx%ld",
                plan.size(), plan.front().position.x, plan.front().position.y,
                (desktop.work.bottom - desktop.work.top) / desktop.spacing.y, desktop.spacing.x, desktop.spacing.y);
        }
        std::vector<PCUITEMID_CHILD> ids;
        std::vector<POINT> points;
        for (const auto& entry : plan) {
            const auto& current = desktop.items.at(entry.key);
            if (SamePoint(current.position, entry.position)) continue;
            ids.push_back(current.child.get());
            points.push_back(entry.position);
        }
        if (ids.empty()) {
            CPPLOG_INFO("VDD_ICONS", "%s verified items=%zu wrote=%d", phase, plan.size(), wrote);
            return true;
        }
        if (!ready()) continue;
        hr = desktop.view->SelectAndPositionItems(static_cast<UINT>(ids.size()), ids.data(),
                                                 points.data(), SVSI_POSITIONITEM);
        if (FAILED(hr)) break;
        wrote = true;
        // 下一轮重新打开 Explorer 读取实际位置，不能只看写入返回值。
    }
    CPPLOG_WARN("VDD_ICONS", "%s unverified hr=0x%08lx wrote=%d", phase, hr, wrote);
    (void)wrote;
    return false;
}
}  // namespace

Snapshot* CaptureOrder() {
    if (IsSystemDisplayProcess()) return nullptr;
    Desktop desktop;
    if (FAILED(desktop.Read(true)) || desktop.items.empty()) return nullptr;
    auto saved = std::make_unique<Snapshot>();
    saved->ordered = Ordered(desktop);
    saved->spacing = desktop.spacing;
    saved->areas = std::move(desktop.areas);
    return saved.release();
}

void FreeOrder(Snapshot* snapshot) { delete snapshot; }

void RestoreOrder(const Snapshot* before, const Snapshot* original) {
    if (before) Position(*before, true, [] { return true; }, original);
}

Snapshot Capture() {
    Desktop desktop;
    Snapshot saved;
    const HRESULT hr = desktop.Read();
    if (SUCCEEDED(hr)) saved.ordered = Ordered(desktop);
    CPPLOG_INFO("VDD_ICONS", "capture items=%zu autoArrange=%d hr=0x%08lx",
                saved.ordered.size(), hr == HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED), hr);
    return saved;
}

void Reflow(Snapshot& saved, int width, int height, const std::function<bool()>& target_active) {
    if (saved.ordered.empty() || (saved.applied_width == width && saved.applied_height == height)) return;
    if (Position(saved, false, target_active)) {
        saved.applied_width = width;
        saved.applied_height = height;
    }
}

void Restore(Snapshot& saved) {
    if (!saved.ordered.empty() && saved.original_layout_active)
        Position(saved, true, saved.original_layout_active);
    saved = {};
}
}  // namespace desktop_icons
