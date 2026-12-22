// 替换显示 API，执行真实独占/恢复逻辑，不改变测试机的显示配置。
#include "../display/virtual_display_control.h"
#include "../service/desktop_service_input_client.h"
#include <algorithm>
#include <cstdarg>
#include <cstring>
#include <cstdio>
#include <iostream>
#include <stdexcept>

#define CHECK(value) do { if (!(value)) throw std::runtime_error(#value); } while (0)

namespace {
std::vector<DISPLAYCONFIG_PATH_INFO> current_paths;
std::vector<DISPLAYCONFIG_PATH_INFO> saved_paths;
std::vector<DISPLAYCONFIG_MODE_INFO> active_modes;
std::vector<DISPLAYCONFIG_MODE_INFO> saved_modes;
LONG apply_result = ERROR_SUCCESS;
std::vector<DISPLAYCONFIG_PATH_INFO> available_paths;
bool ignore_apply = false;
bool fail_temporary = false;
bool invalid_temporary_timing = false;
bool reject_restore_timings = false;
bool distort_restore_trial = false;
unsigned source_only_persists = 0;
bool reject_supplied_target = false;
LONG validation_result = ERROR_SUCCESS;
int service_calls = 0;
LONG service_status = ERROR_SUCCESS;
bool reassigned_target = false;
std::vector<DISPLAYCONFIG_PATH_INFO> clone_readback;
std::vector<DISPLAYCONFIG_MODE_INFO> clone_modes;
unsigned clone_trials = 0;
bool wrong_clone = false;

LONG WINAPI TestBufferSizes(UINT32 flags, UINT32* paths, UINT32* modes) {
    *paths = static_cast<UINT32>((flags == QDC_DATABASE_CURRENT ? saved_paths :
        (flags & QDC_ALL_PATHS) ? available_paths : current_paths).size());
    *modes = static_cast<UINT32>((flags == QDC_DATABASE_CURRENT ? saved_modes : active_modes).size());
    return ERROR_SUCCESS;
}
LONG WINAPI TestQuery(UINT32 flags, UINT32* paths, DISPLAYCONFIG_PATH_INFO* path_data,
    UINT32* modes, DISPLAYCONFIG_MODE_INFO* mode_data, DISPLAYCONFIG_TOPOLOGY_ID* topology) {
    const auto& source_paths = flags == QDC_DATABASE_CURRENT ? saved_paths :
        (flags & QDC_ALL_PATHS) ? available_paths : current_paths;
    const auto& source_modes = flags == QDC_DATABASE_CURRENT ? saved_modes : active_modes;
    CHECK((flags == QDC_DATABASE_CURRENT) == (topology != nullptr));
    CHECK(*paths >= source_paths.size() && *modes >= source_modes.size());
    std::copy(source_paths.begin(), source_paths.end(), path_data);
    std::copy(source_modes.begin(), source_modes.end(), mode_data);
    *paths = static_cast<UINT32>(source_paths.size());
    *modes = static_cast<UINT32>(source_modes.size());
    return ERROR_SUCCESS;
}
LONG WINAPI TestDeviceInfo(DISPLAYCONFIG_DEVICE_INFO_HEADER* header) {
    if (header->type == DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME) {
        auto* name = reinterpret_cast<DISPLAYCONFIG_SOURCE_DEVICE_NAME*>(header);
        wcscpy_s(name->viewGdiDeviceName, header->id == 1
            ? L"\\\\.\\DISPLAY2" : L"\\\\.\\DISPLAY1");
        return ERROR_SUCCESS;
    }
    if (header->type == DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME) {
        auto* name = reinterpret_cast<DISPLAYCONFIG_TARGET_DEVICE_NAME*>(header);
        if (reassigned_target && header->adapterId.LowPart == 0 && header->id == 14) {
            wcscpy_s(name->monitorDevicePath, L"unrelated-monitor");
            return ERROR_SUCCESS;
        }
        wcscpy_s(name->monitorDevicePath, (header->adapterId.LowPart == 23 && (header->id == 14 || header->id == 18)) || header->adapterId.LowPart == 44
            ? L"\\\\?\\display#psccdd0#5&0&uId256#{abc}"
            : L"\\\\?\\display#physical#5&0&UID256#{abc}");
        return ERROR_SUCCESS;
    }
    return ERROR_NOT_SUPPORTED;
}
LONG WINAPI TestApply(UINT32 count, DISPLAYCONFIG_PATH_INFO* paths,
    UINT32 mode_count, DISPLAYCONFIG_MODE_INFO* modes, UINT32 flags) {
    if (count == 2 && !clone_readback.empty() && !mode_count) {
        CHECK(flags & SDC_USE_SUPPLIED_DISPLAY_CONFIG);
        CHECK((flags & SDC_VIRTUAL_MODE_AWARE) && !(flags & SDC_SAVE_TO_DATABASE));
        CHECK(paths[0].sourceInfo.sourceModeInfoIdx == DISPLAYCONFIG_PATH_SOURCE_MODE_IDX_INVALID);
        CHECK(paths[1].sourceInfo.sourceModeInfoIdx == DISPLAYCONFIG_PATH_SOURCE_MODE_IDX_INVALID);
        CHECK(paths[0].sourceInfo.cloneGroupId == paths[1].sourceInfo.cloneGroupId);
        CHECK(paths[0].sourceInfo.cloneGroupId != DISPLAYCONFIG_PATH_CLONE_GROUP_INVALID);
        CHECK(paths[0].targetInfo.adapterId.LowPart == 0 && paths[1].targetInfo.adapterId.LowPart == 44);
        if (flags & SDC_VALIDATE) return validation_result;
        ++clone_trials;
        current_paths = clone_readback;
        active_modes = clone_modes;
        if (wrong_clone) {
            ++current_paths[1].sourceInfo.id;
            auto mode = active_modes.front();
            mode.id = current_paths[1].sourceInfo.id;
            current_paths[1].sourceInfo.modeInfoIdx = static_cast<UINT32>(active_modes.size());
            active_modes.push_back(mode);
        } else {
            available_paths = current_paths;
        }
        return ERROR_SUCCESS;
    }
    if (flags & SDC_VALIDATE) {
        if (validation_result != ERROR_SUCCESS) return validation_result;
        CHECK(count == 1 && mode_count == 0);
        const auto& path = paths[0];
        if (path.flags & DISPLAYCONFIG_PATH_SUPPORT_VIRTUAL_MODE) {
            if (!(flags & SDC_VIRTUAL_MODE_AWARE) ||
                path.sourceInfo.cloneGroupId == DISPLAYCONFIG_PATH_CLONE_GROUP_INVALID ||
                path.sourceInfo.sourceModeInfoIdx != DISPLAYCONFIG_PATH_SOURCE_MODE_IDX_INVALID)
                return ERROR_INVALID_PARAMETER;
        } else if ((flags & SDC_VIRTUAL_MODE_AWARE) ||
                   path.sourceInfo.modeInfoIdx != DISPLAYCONFIG_PATH_MODE_IDX_INVALID) {
            return ERROR_INVALID_PARAMETER;
        }
        return ERROR_SUCCESS;
    }
    if (reject_restore_timings) {
        for (UINT32 i = 0; i < count; ++i) {
            if (paths[i].targetInfo.modeInfoIdx != DISPLAYCONFIG_PATH_MODE_IDX_INVALID)
                return ERROR_INVALID_PARAMETER;
        }
        if (flags & SDC_SAVE_TO_DATABASE) ++source_only_persists;
    }
    if (ignore_apply) return ERROR_SUCCESS;
    if (apply_result != ERROR_SUCCESS) return apply_result;
    if (reject_supplied_target) {
        UINT32 active = 0; const DISPLAYCONFIG_PATH_INFO* target = nullptr;
        for (UINT32 i = 0; i < count; ++i) if (paths[i].flags & DISPLAYCONFIG_PATH_ACTIVE) { ++active; target = &paths[i]; }
        if (active == 1 && target->targetInfo.modeInfoIdx != DISPLAYCONFIG_PATH_MODE_IDX_INVALID)
            return ERROR_GEN_FAILURE;
    }
    if (fail_temporary && !(flags & SDC_SAVE_TO_DATABASE)) return ERROR_GEN_FAILURE;
    if (invalid_temporary_timing && !(flags & SDC_SAVE_TO_DATABASE) && count == 1 &&
        paths[0].targetInfo.modeInfoIdx != DISPLAYCONFIG_PATH_MODE_IDX_INVALID)
        return ERROR_BAD_CONFIGURATION;
    CHECK(flags & SDC_APPLY);
    current_paths.assign(paths, paths + count);
    active_modes.clear();
    if (mode_count) active_modes.assign(modes, modes + mode_count);
    if (distort_restore_trial && !(flags & SDC_SAVE_TO_DATABASE) && !active_modes.empty())
        active_modes.front().sourceMode.width++;
    if (flags & SDC_SAVE_TO_DATABASE) {
        saved_paths = current_paths;
        saved_modes = active_modes;
    }
    return ERROR_SUCCESS;
}
void ExitGameFullscreen() {
    current_paths = saved_paths;
    active_modes = saved_modes;
}
bool IsActive(UINT32 source) {
    return std::any_of(current_paths.begin(), current_paths.end(), [source](const auto& path) {
        return path.sourceInfo.id == source && (path.flags & DISPLAYCONFIG_PATH_ACTIVE);
    });
}
}

namespace hardware_simulator {
struct TestDisplayService {
    static TestDisplayService& Instance() {
        static TestDisplayService service;
        return service;
    }
    bool RestoreDisplayConfiguration(const std::vector<DISPLAYCONFIG_PATH_INFO>& paths,
        const std::vector<DISPLAYCONFIG_MODE_INFO>& modes, LONG& status, bool persist) {
        ++service_calls;
        CHECK(persist && paths.size() == 1 && modes.size() == 1);
        const auto& path = paths.front();
        const auto& mode = modes.front();
        CHECK(path.targetInfo.adapterId.LowPart == 23 && path.targetInfo.id == 14);
        CHECK(path.flags == DISPLAYCONFIG_PATH_ACTIVE && path.sourceInfo.modeInfoIdx == 0);
        CHECK(path.targetInfo.modeInfoIdx == DISPLAYCONFIG_PATH_MODE_IDX_INVALID);
        CHECK(path.targetInfo.refreshRate.Numerator == 60 && path.targetInfo.refreshRate.Denominator == 1);
        CHECK(path.targetInfo.scanLineOrdering == DISPLAYCONFIG_SCANLINE_ORDERING_PROGRESSIVE);
        CHECK(mode.infoType == DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE && mode.id == path.sourceInfo.id);
        CHECK(mode.sourceMode.width == 2448 && mode.sourceMode.height == 1848);
        CHECK(mode.sourceMode.position.x == 0 && mode.sourceMode.position.y == 0);
        CHECK(mode.adapterId.LowPart == path.sourceInfo.adapterId.LowPart);
        status = service_status;
        if (status == ERROR_SUCCESS) {
            saved_paths = current_paths = paths;
            saved_modes = active_modes = modes;
        }
        return true;
    }
};
}

// 测试中捕获真正的格式化日志，不依赖本机 cpp_log 安装或写入日志文件。
#include "../cpp_log_shim.h"
#undef CPPLOG_WARN
namespace {
std::string mismatch_log;
void CaptureWarning(const char* tag, const char* format, ...) {
    if (std::string(tag) != "DISPLAY_RESTORE" || !std::strstr(format, "field=")) return;
    char line[512]{};
    va_list args;
    va_start(args, format);
    std::vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    mismatch_log = line;
}
}
#define CPPLOG_WARN(...) CaptureWarning(__VA_ARGS__)
namespace parsec_vdd {
int unplug_calls = 0;
DWORD TestUnplug(HANDLE, int uid) {
    CHECK(uid == 12);
    ++unplug_calls;
    return ERROR_SUCCESS;
}
}
#define VddTryRemoveDisplay TestUnplug
#define DesktopServiceInputClient TestDisplayService
#define GetDisplayConfigBufferSizes TestBufferSizes
#define QueryDisplayConfig TestQuery
#define DisplayConfigGetDeviceInfo TestDeviceInfo
#define SetDisplayConfig TestApply
#include "../display/virtual_display_control.cc"
#undef DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
#undef GetDisplayConfigBufferSizes
#undef QueryDisplayConfig
#undef DisplayConfigGetDeviceInfo
#undef VddTryRemoveDisplay
#undef SetDisplayConfig
#undef DesktopServiceInputClient

// 复现双屏复制：数据库保存等比缩放，驱动在像素一一对应时报告 IDENTITY。
static void TestScalingReadback(std::vector<DISPLAYCONFIG_PATH_INFO> request,
                                std::vector<DISPLAYCONFIG_MODE_INFO> timings) {
    auto& source = timings[0].sourceMode;
    source.width = 2560;
    source.height = 1600;
    for (auto& path : request) {
        path.targetInfo.scaling = DISPLAYCONFIG_SCALING_ASPECTRATIOCENTEREDMAX;
        path.targetInfo.rotation = DISPLAYCONFIG_ROTATION_IDENTITY;
    }
    auto probe = [&](bool same_size, bool target_present, bool alter_database, bool quarter_turn) {
        available_paths = request;
        unsigned saves = 0;
        auto applied = [&](const auto& ps, const auto& ms, bool persist) -> LONG {
            current_paths = ps;
            active_modes = ms;
            for (auto& path : current_paths) {
                if (target_present) {
                    DISPLAYCONFIG_MODE_INFO target{};
                    target.infoType = DISPLAYCONFIG_MODE_INFO_TYPE_TARGET;
                    target.adapterId = path.targetInfo.adapterId;
                    target.id = path.targetInfo.id;
                    target.targetMode.targetVideoSignalInfo.activeSize = {
                        quarter_turn ? source.height : source.width, quarter_turn ? source.width : source.height};
                    if (!same_size) ++target.targetMode.targetVideoSignalInfo.activeSize.cx;
                    path.targetInfo.modeInfoIdx = static_cast<UINT32>(active_modes.size());
                    active_modes.push_back(target);
                }
                if (!persist || alter_database) path.targetInfo.scaling = DISPLAYCONFIG_SCALING_IDENTITY;
            }
            if (persist) { ++saves; saved_paths = current_paths; saved_modes = active_modes; }
            return ERROR_SUCCESS;
        };
        mismatch_log.clear();
        bool ok = RestoreWithFreshTiming(request, timings, TargetInterfaces(request), true, applied);
        CHECK(saves == static_cast<unsigned>(same_size && target_present));
        if (!ok) {
            CHECK(mismatch_log.find(alter_database ? "readback=database" : "readback=active") != std::string::npos);
            CHECK(mismatch_log.find("field=scaling expected=4 actual=1") != std::string::npos);
        }
        return ok;
    };
    CHECK(probe(true, true, false, false));
    CHECK(!probe(false, true, false, false));
    CHECK(!probe(true, false, false, false));
    CHECK(!probe(true, true, true, false));
    for (auto& path : request) path.targetInfo.rotation = DISPLAYCONFIG_ROTATION_ROTATE90;
    CHECK(probe(true, true, false, true));
}

class VirtualDisplayControlTestPeer {
public:
    static void Run() {
        const char* failure = nullptr;
        CHECK(VirtualDisplayControl::AddDisplay(false, {}, &failure) < 0);
        CHECK(std::strcmp(failure, "virtual_display_unavailable") == 0);
        VirtualDisplayControl::initialized_ = true;
        VirtualDisplayControl::vdd_handle_ = reinterpret_cast<HANDLE>(1);
        VirtualDisplayControl::has_backup_ = true;
        CHECK(VirtualDisplayControl::AddDisplay(true, {}, &failure) < 0);
        CHECK(std::strcmp(failure, "virtual_display_busy") == 0);
        VirtualDisplayControl::has_backup_ = false;
        VirtualDisplayControl::vdd_handle_ = INVALID_HANDLE_VALUE;
        VirtualDisplayControl::initialized_ = false;

        current_paths.resize(2);
        active_modes.resize(2);
        for (UINT32 i = 0; i < 2; ++i) {
            current_paths[i].flags = DISPLAYCONFIG_PATH_ACTIVE;
            current_paths[i].sourceInfo.id = i;
            current_paths[i].sourceInfo.modeInfoIdx = i;
            current_paths[i].targetInfo.id = i;
            current_paths[i].targetInfo.modeInfoIdx = DISPLAYCONFIG_PATH_MODE_IDX_INVALID;
            active_modes[i].id = i;
            active_modes[i].infoType = DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE;
            active_modes[i].sourceMode.position.x = 1920 * i;
        }
        saved_paths = current_paths;
        saved_modes = active_modes;
        VirtualDisplay::DisplayInfo info;
        saved_modes[0].sourceMode.width = 3840;
        active_modes[0].sourceMode.width = 1920; // 游戏正在使用临时模式。
        info.device_name = "\\\\.\\DISPLAY2";
        VirtualDisplayControl::displays_.push_back(std::make_unique<VirtualDisplay>(
            VirtualDisplay::DisplayConfig(1920, 1080), info, 42));

        // A new monitor set may have database paths without modes. Never publish that backup.
        const auto database_modes = saved_modes;
        saved_modes.clear();
        CHECK(!VirtualDisplayControl::SetPrimaryDisplayOnly(42));
        CHECK(!VirtualDisplayControl::HasPendingConfiguration());
        CHECK(IsActive(0) && IsActive(1));
        saved_modes = database_modes;
        CHECK(VirtualDisplayControl::SetPrimaryDisplayOnly(42));
        CHECK(!IsActive(0) && IsActive(1));
        CHECK(active_modes[1].sourceMode.position.x == 0);
        ExitGameFullscreen();
        CHECK(!IsActive(0) && IsActive(1)); // 原 bug：保存布局仍启用实体屏。
        CHECK(!VirtualDisplayControl::SetPrimaryDisplayOnly(42));

        CHECK(!desktop_icons::IsEnabled());
        desktop_icons::SetEnabled(true);
        CHECK(desktop_icons::IsEnabled());
        exclusive_icons.ordered.push_back({L"old", {10, 20}});
        desktop_icons::SetEnabled(false);
        CHECK(!desktop_icons::IsEnabled());
        CHECK(VirtualDisplayControl::HasPendingConfiguration());
        desktop_icons::SetEnabled(true);
        CHECK(exclusive_icons.ordered.empty());
        exclusive_icons.applied_width = 1920;
        apply_result = ERROR_GEN_FAILURE;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(exclusive_icons.applied_width == 1920);
        CHECK(VirtualDisplayControl::HasPendingConfiguration());
        ExitGameFullscreen();
        CHECK(!IsActive(0) && IsActive(1));

        apply_result = ERROR_SUCCESS;
        fail_temporary = true;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(VirtualDisplayControl::HasPendingConfiguration());
        CHECK(saved_modes[0].sourceMode.width == 3840);
        fail_temporary = false;
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(exclusive_icons.applied_width == 0);
        CHECK(!VirtualDisplayControl::HasPendingConfiguration());
        CHECK(IsActive(0) && IsActive(1));
        CHECK(active_modes[1].sourceMode.position.x == 1920);
        CHECK(active_modes[0].sourceMode.width == 1920);
        CHECK(saved_modes[0].sourceMode.width == 3840);
        ExitGameFullscreen();
        CHECK(active_modes[0].sourceMode.width == 3840);
        CHECK(IsActive(0) && IsActive(1));
        CHECK(active_modes[1].sourceMode.position.x == 1920);
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(VirtualDisplayControl::SetPrimaryDisplayOnly(42));
        VirtualDisplayControl::Shutdown();
        CHECK(!VirtualDisplayControl::HasPendingConfiguration());
        CHECK(IsActive(0) && IsActive(1));
        // 目标时序被驱动拒绝时，保留源尺寸重选目标时序；原备份必须完整恢复。
        DISPLAYCONFIG_MODE_INFO target_mode{};
        target_mode.infoType = DISPLAYCONFIG_MODE_INFO_TYPE_TARGET;
        target_mode.id = current_paths[1].targetInfo.id;
        current_paths[1].targetInfo.modeInfoIdx = static_cast<UINT32>(active_modes.size());
        active_modes.push_back(target_mode);
        saved_paths = current_paths; saved_modes = active_modes;
        reject_supplied_target = true;
        CHECK(VirtualDisplayControl::SetPrimaryDisplayOnly(42));
        CHECK(current_paths.size() == 1 && active_modes.size() == 1);
        CHECK(current_paths[0].sourceInfo.id == 1 && current_paths[0].sourceInfo.modeInfoIdx == 0);
        CHECK(current_paths[0].targetInfo.modeInfoIdx == DISPLAYCONFIG_PATH_MODE_IDX_INVALID);
        CHECK(active_modes[0].sourceMode.position.x == 0);
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(current_paths.size() == 2 && active_modes.size() == 3);
        CHECK(current_paths[1].targetInfo.modeInfoIdx == 2);
        reject_supplied_target = false;
        // 同一个源、同号 target（不同适配器），即使实体屏排第一也只选本次 VDD。
        exclusive_created_uid = 0;
        VirtualDisplay::DisplayInfo inserted{};
        inserted.is_virtual = true;
        inserted.active = true;
        inserted.raw_screen_id = 0;
        inserted.device_name = R"(\\.\DISPLAY1)";
        VirtualDisplayControl::displays_.push_back(std::make_unique<VirtualDisplay>(
            VirtualDisplay::DisplayConfig(1920, 1080), inserted, 0));
        current_paths[0].targetInfo.id = current_paths[1].targetInfo.id = 14;
        current_paths[1].targetInfo.adapterId.LowPart = 23;
        current_paths[0].sourceInfo.id = current_paths[1].sourceInfo.id = 0;
        current_paths[1].sourceInfo.modeInfoIdx = 0; // shared source (clone)
        active_modes.back().id = 14;
        active_modes.back().adapterId.LowPart = 23;
        for (auto& p : current_paths) p.targetInfo.targetAvailable = TRUE;
        saved_paths = available_paths = current_paths;
        saved_modes = active_modes;
        available_paths[1].flags |= DISPLAYCONFIG_PATH_SUPPORT_VIRTUAL_MODE;
        pre_insert_paths = {current_paths.front()};
        pre_insert_modes = active_modes;
        CHECK(VirtualDisplayControl::SetPrimaryDisplayOnly(0));
        CHECK(current_paths.size() == 1 && current_paths[0].targetInfo.adapterId.LowPart == 23);
        CHECK(VirtualDisplayControl::VerifyExclusiveTarget(0));
        CHECK(SetOwnedExclusiveMode(0, {1920, 1080, 60}));
        CHECK(active_modes.size() == 1 && active_modes.front().sourceMode.width == 1920);
        ignore_apply = true;
        CHECK(!SetOwnedExclusiveMode(0, {1920, 1080, 120}));
        CHECK(!SetOwnedExclusiveMode(0, {2560, 1440, 60}));
        ignore_apply = false;
        CHECK(!SetOwnedExclusiveMode(1, {2560, 1440, 60}));
        CHECK(active_modes.front().sourceMode.width == 1920);
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(current_paths.size() == 1 && current_paths[0].targetInfo.adapterId.LowPart == 0);
        CHECK(saved_paths.size() == 2);
        // 目标只存在于全部候选路径中。驱动返回成功但活动布局未改变时必须失败并可恢复。
        available_paths[1].flags = 0;
        ignore_apply = true;
        CHECK(!VirtualDisplayControl::SetPrimaryDisplayOnly(0));
        ignore_apply = false;
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(VirtualDisplayControl::SetPrimaryDisplayOnly(0));
        CHECK(VirtualDisplayControl::VerifyExclusiveTarget(0));
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        // 锁屏可枚举目标，但 Default 桌面的 SDC_VALIDATE 或 SDC_APPLY 会被拒绝。
        exclusive_requested_mode = {2448, 1848, 60};
        available_paths[1].flags |= DISPLAYCONFIG_PATH_SUPPORT_VIRTUAL_MODE;
        for (const bool deny_validation : {true, false}) {
            validation_result = deny_validation ? ERROR_ACCESS_DENIED : ERROR_SUCCESS;
            apply_result = deny_validation ? ERROR_SUCCESS : ERROR_ACCESS_DENIED;
            const auto before = service_calls;
            CHECK(VirtualDisplayControl::SetPrimaryDisplayOnly(0));
            CHECK(service_calls == before + 1);
            CHECK(VirtualDisplayControl::VerifyExclusiveTarget(0));
            validation_result = apply_result = ERROR_SUCCESS;
            CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        }
        validation_result = service_status = ERROR_ACCESS_DENIED;
        const auto before_denial = service_calls;
        CHECK(!VirtualDisplayControl::SetPrimaryDisplayOnly(0));
        CHECK(service_calls == before_denial + 1);
        CHECK(VirtualDisplayControl::HasPendingConfiguration());
        validation_result = service_status = ERROR_SUCCESS;
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());

        // 断开时只在原目标确已离线且唯一活动输出是本次 VDD 时允许移除。
        auto owned = available_paths[1];
        owned.flags = DISPLAYCONFIG_PATH_ACTIVE;
        owned.sourceInfo.modeInfoIdx = 0;
        owned.targetInfo.modeInfoIdx = DISPLAYCONFIG_PATH_MODE_IDX_INVALID;
        auto physical = available_paths[0];
        physical.targetInfo.modeInfoIdx = 1;
        DISPLAYCONFIG_MODE_INFO source{};
        source.infoType = DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE;
        source.sourceMode.width = 3840;
        source.sourceMode.height = 2160;
        physical.sourceInfo.modeInfoIdx = 0;
        auto backup = [&] {
            VirtualDisplayControl::original_paths_ = {physical};
            VirtualDisplayControl::original_modes_ = {source, target_mode};
            VirtualDisplayControl::persistent_paths_ = {owned};
            VirtualDisplayControl::persistent_modes_ = {source};
            VirtualDisplayControl::has_backup_ = true;
        };
        invalid_temporary_timing = true;
        backup();
        available_paths.clear();  // 无法取得完整拓扑。
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        available_paths = {owned, physical};  // 另外的活动目标，不能丢备份。
        available_paths[1].targetInfo.id++;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        available_paths = {owned};
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(!VirtualDisplayControl::HasPendingConfiguration());
        CHECK(current_paths.size() == 1 && SameTarget(current_paths[0].targetInfo, owned.targetInfo));

        // 原目标重新上线，允许驱动重选时序，仍然应用原来的源尺寸与目标。
        backup();
        available_paths = {owned, physical};
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(current_paths.size() == 1 && SameTarget(current_paths[0].targetInfo, physical.targetInfo));
        CHECK(active_modes.size() == 1 && active_modes[0].sourceMode.width == 3840);
        CHECK(saved_paths.size() == 1 && SameTarget(saved_paths[0].targetInfo, owned.targetInfo));
        // 同一 adapter 的数字槽被另一屏复用，只能按原设备接口重绑。
        auto active = std::vector<DISPLAYCONFIG_PATH_INFO>{physical};
        auto timings = std::vector<DISPLAYCONFIG_MODE_INFO>{source, target_mode};
        const auto names = TargetInterfaces(active);
        reassigned_target = true;
        available_paths = {physical};
        CHECK(!ResolveRestoreTargets(active, timings, names));
        auto reattached = physical;
        ++reattached.targetInfo.id;
        available_paths.push_back(reattached);
        CHECK(ResolveRestoreTargets(active, timings, names));
        CHECK(active[0].targetInfo.id == reattached.targetInfo.id && timings[1].id == reattached.targetInfo.id);
        reassigned_target = false;

        // Both snapshots return 87 for old target timings. Two cloned outputs share a
        // source; the persisted desktop and temporary game resolution remain separate.
        auto other = physical;
        other.targetInfo.adapterId.LowPart = 23;
        other.targetInfo.modeInfoIdx = 2;
        target_mode.id = physical.targetInfo.id;
        auto other_mode = target_mode;
        other_mode.adapterId = other.targetInfo.adapterId;
        std::vector<DISPLAYCONFIG_PATH_INFO> clones{physical, other};
        available_paths = clones;
        VirtualDisplayControl::original_paths_ = VirtualDisplayControl::persistent_paths_ = clones;
        VirtualDisplayControl::original_modes_ = {source, target_mode, other_mode};
        VirtualDisplayControl::persistent_modes_ = VirtualDisplayControl::original_modes_;
        VirtualDisplayControl::persistent_modes_[0].sourceMode.width = 2560;
        active_backup_names = persistent_backup_names = TargetInterfaces(clones);
        VirtualDisplayControl::has_backup_ = true;
        reject_restore_timings = true;
        distort_restore_trial = true;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(VirtualDisplayControl::HasPendingConfiguration() && source_only_persists == 0);
        distort_restore_trial = false;
        available_paths.pop_back();
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(source_only_persists == 0);
        available_paths = clones;
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(!VirtualDisplayControl::HasPendingConfiguration() && source_only_persists == 1);
        CHECK(saved_paths.size() == 2 && saved_modes.size() == 1 && active_modes.size() == 1);
        CHECK(saved_paths[0].sourceInfo.modeInfoIdx == saved_paths[1].sourceInfo.modeInfoIdx);
        CHECK(saved_modes[0].sourceMode.width == 2560 && active_modes[0].sourceMode.width == 3840);
        reject_restore_timings = false;
        TestScalingReadback(clones, {source, target_mode, other_mode});
        // 独占时同一显示器接口仅在另一适配器上可用；复制成功后 Windows 重新暴露共享源。
        invalid_temporary_timing = false;
        auto moved = other;
        moved.sourceInfo.adapterId.LowPart = moved.targetInfo.adapterId.LowPart = 44;
        moved.targetInfo.id = 256;
        auto present = physical;
        moved.flags = present.flags = DISPLAYCONFIG_PATH_ACTIVE | DISPLAYCONFIG_PATH_SUPPORT_VIRTUAL_MODE;
        auto absent = other;
        absent.targetInfo.targetAvailable = FALSE;
        absent.flags = 0;
        auto duplicate = moved;
        ++duplicate.targetInfo.id;
        available_paths = {present, absent, moved, duplicate};
        current_paths = saved_paths = {physical};
        active_modes = saved_modes = {source, target_mode};
        clone_readback = clones;
        clone_modes = {source, target_mode, other_mode};
        clone_readback[1].targetInfo.id = clone_modes[2].id = 18;
        clone_readback[0].sourceInfo.id = clone_readback[1].sourceInfo.id = clone_modes[0].id = 7;
        VirtualDisplayControl::persistent_paths_ = VirtualDisplayControl::original_paths_ = clones;
        VirtualDisplayControl::persistent_modes_ = VirtualDisplayControl::original_modes_ = {source, target_mode, other_mode};
        VirtualDisplayControl::persistent_modes_[0].sourceMode.width = 2560;
        persistent_backup_names = active_backup_names = TargetInterfaces(clones);
        VirtualDisplayControl::has_backup_ = true;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(clone_trials == 0 && saved_paths.size() == 1);
        available_paths.pop_back();
        validation_result = ERROR_ACCESS_DENIED;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(clone_trials == 0 && saved_paths.size() == 1 && VirtualDisplayControl::HasPendingConfiguration());
        validation_result = ERROR_SUCCESS;
        wrong_clone = true;
        CHECK(!VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(clone_trials == 1 && saved_paths.size() == 1 && current_paths.size() == 1);
        CHECK(VirtualDisplayControl::HasPendingConfiguration());
        wrong_clone = false;
        CHECK(VirtualDisplayControl::RestoreDisplayConfiguration());
        CHECK(clone_trials == 2 && saved_paths.size() == 2 && current_paths.size() == 2);
        CHECK(saved_paths[1].targetInfo.id == 18 && current_paths[1].targetInfo.id == 18);
        CHECK(current_paths[0].sourceInfo.id == 7 && current_paths[1].sourceInfo.id == 7);
        CHECK(saved_modes.front().sourceMode.width == 2560 && active_modes.front().sourceMode.width == 3840);
        CHECK(!VirtualDisplayControl::HasPendingConfiguration());
        // 实际终止入口：恢复错误仍拔本次屏，备份和所有权都结束；旧租约重复释放不再发 IO。
        exclusive_created_uid = 12;
        VirtualDisplayControl::has_backup_ = true;
        VirtualDisplayControl::persistent_paths_ = clones;
        apply_result = ERROR_GEN_FAILURE;
        CHECK(!VirtualDisplayControl::FinishExclusiveDisplay(11));
        CHECK(VirtualDisplayControl::HasPendingConfiguration() && parsec_vdd::unplug_calls == 0);
        CHECK(VirtualDisplayControl::FinishExclusiveDisplay(12));
        CHECK(!VirtualDisplayControl::HasPendingConfiguration() && exclusive_created_uid == -1);
        CHECK(VirtualDisplayControl::persistent_paths_.empty() && VirtualDisplayControl::original_modes_.empty());
        CHECK(!VirtualDisplayControl::FinishExclusiveDisplay(12) && parsec_vdd::unplug_calls == 1);
        apply_result = ERROR_SUCCESS;
        // 驱动拒绝第一次拔除；只有能再次确认同一 PnP 接入实例才允许重发。
        const ExclusiveInstance original{"DISPLAY-instance-A", 42};
        for (int scenario = 0; scenario < 4; ++scenario) {
            int reads = 0, removes = 0;
            const auto read = [&]() -> ExclusiveInstance {
                if (++reads == 1 || scenario == 0) return original;
                if (scenario == 1) return {original.path, 43};
                if (scenario == 2) return {"DISPLAY-instance-B", 42};
                return {};
            };
            UnplugExclusive(0, original, read, [&]() -> DWORD {
                return ++removes == 1 ? ERROR_BUSY : ERROR_SUCCESS;
            }, [] {});
            CHECK(removes == (scenario == 0 ? 2 : 1));
        }
        int calls = 0;
        CHECK(UnplugExclusive(0, original, [] { return ExclusiveInstance{"new", 50}; },
            [&]() -> DWORD { ++calls; return ERROR_SUCCESS; }, [] {}));
        CHECK(calls == 0);
        VirtualDisplayControl::displays_.clear();
    }
};

int main() {
    try { VirtualDisplayControlTestPeer::Run(); }
    catch (const std::exception& error) { std::cerr << error.what() << '\n'; return 1; }
    std::cout << "exclusive fullscreen exit and restore passed\n";
}
