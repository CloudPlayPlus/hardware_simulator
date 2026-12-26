#include "gamecontroller_manager.h"
#include "../cpp_log_shim.h"
#include "rumble_callback_registry.h"

#include <sstream>
#include <mutex>
#include <utility>
#include <Xinput.h>

PVIGEM_CLIENT GameControllerManager::vigem_client = nullptr;
bool GameControllerManager::initialized = false;
std::array<PVIGEM_TARGET, 4> GameControllerManager::controllers = {};

namespace {
// 原生手柄线程和旧方法通道共享四个物理槽。SDK 通知只走 cookie 表，不反向取设备锁。
std::recursive_mutex devices;
std::array<bool,4> native_slots{};
struct RumbleContext { HWND window = nullptr; UINT message = 0; int token = 0; int id = 0; bool registered = false; uintptr_t cookie = 0; uintptr_t owner = 0; };
std::array<RumbleContext, 4> rumble_contexts;
RumbleCallbackRegistry& RumbleCallbacks() {
  // SDK callbacks can outlive plugin teardown. The registry has process
  // lifetime, while its bounded active entries are removed on unregister.
  static auto* registry = new RumbleCallbackRegistry();
  return *registry;
}
void UnregisterRumble(PVIGEM_TARGET target, RumbleContext& context) {
  RumbleCallbacks().Remove(context.cookie);
  context.cookie = 0;
  if (context.registered) vigem_target_x360_unregister_notification(target);
  context.registered = false;
}
void CALLBACK OnRumble(PVIGEM_CLIENT, PVIGEM_TARGET, UCHAR large_motor, UCHAR small_motor, UCHAR, LPVOID user) {
  const auto context = RumbleCallbacks().Lookup(reinterpret_cast<uintptr_t>(user));
  if (!context) return;
  if (context->native) {
    context->native(large_motor, small_motor);
    return;
  }
  PostMessageW(reinterpret_cast<HWND>(context->window), context->message, reinterpret_cast<WPARAM>(user),
      static_cast<LPARAM>((static_cast<unsigned>(large_motor) << 8) | small_motor));
}
}

bool GameControllerManager::ResolveRumble(uintptr_t owner, WPARAM cookie, int& id, int& token) {
  // Resolve on the same window thread that handles subscribe/remove. A
  // callback may have copied its metadata before its registration was removed.
  const auto context = RumbleCallbacks().Lookup(cookie);
  if (!context || context->owner != owner) return false;
  id = context->controller_id;
  token = context->token;
  return true;
}

bool GameControllerManager::SubscribeRumble(int id, int token, HWND window, UINT message, uintptr_t owner) {
  std::lock_guard<std::recursive_mutex> lock(devices);
  if (id < 1 || id > 4 || native_slots[id - 1] || !controllers[id - 1] || !window || !message) return false;
  auto& context = rumble_contexts[id - 1];
  UnregisterRumble(controllers[id - 1], context);
  const auto cookie = RumbleCallbacks().Register({reinterpret_cast<uintptr_t>(window), message, token, id, owner});
  if (!cookie) return false;
  context = {window, message, token, id, false, cookie, owner};
  const auto status = vigem_target_x360_register_notification(vigem_client, controllers[id - 1], OnRumble, reinterpret_cast<LPVOID>(cookie));
  context.registered = VIGEM_SUCCESS(status);
  if (!context.registered) {
    RumbleCallbacks().Remove(cookie);
    context.cookie = 0;
  }
  return context.registered;
}

void GameControllerManager::StopRumbleNotifications(uintptr_t owner) {
  std::lock_guard<std::recursive_mutex> lock(devices);
  for (int i = 0; i < 4; ++i) {
    if (!native_slots[i] && controllers[i] && rumble_contexts[i].registered && rumble_contexts[i].owner == owner) {
      UnregisterRumble(controllers[i], rumble_contexts[i]);
    }
  }
}

int GameControllerManager::InitializeVigem() {
  vigem_client = vigem_alloc();
  if (vigem_client == nullptr) {
    CPPLOG_ERROR("GAMEPAD", "ViGEm client allocation failed");
    return -1;
  }

  const auto retval = vigem_connect(vigem_client);
  if (!VIGEM_SUCCESS(retval)) {
    vigem_free(vigem_client);
    vigem_client = nullptr;
    CPPLOG_ERROR("GAMEPAD", "ViGEm Bus connection failed: 0x%X",
                 static_cast<unsigned int>(retval));
    return -1;
  }
  initialized = true;
  return 0;
}

int GameControllerManager::CreateGameController(Rumble native) {
  std::lock_guard<std::recursive_mutex> lock(devices);
  if (!initialized && InitializeVigem() != 0) {
    return -1;
  }

  for (int i = 0; i < 4; ++i) {
    if (controllers[i] == nullptr) {
      const auto pad = vigem_target_x360_alloc();
      if (!pad) return -1;

      //
      // Add client to the bus, this equals a plug-in event
      //
      const auto pir = vigem_target_add(vigem_client, pad);

      //
      // Error handling
      //
      if (!VIGEM_SUCCESS(pir)) {
        vigem_target_free(pad);
        CPPLOG_ERROR("GAMEPAD", "ViGEm target add failed: 0x%X",
                     static_cast<unsigned int>(pir));
        return -1;
      }
      controllers[i] = pad;
      native_slots[i] = static_cast<bool>(native);
      if (native) {
        auto& context = rumble_contexts[i];
        const auto cookie = RumbleCallbacks().Register({0, 0, 0, i + 1, 0, std::move(native)});
        context = {nullptr, 0, 0, i + 1, false, cookie, 0};
        if (cookie) {
          const auto status = vigem_target_x360_register_notification(
              vigem_client, pad, OnRumble, reinterpret_cast<LPVOID>(cookie));
          context.registered = VIGEM_SUCCESS(status);
        }
        if (!context.registered) {
          RumbleCallbacks().Remove(cookie);
          context.cookie = 0;
          CPPLOG_WARN("GAMEPAD", "Native gamepad rumble unavailable");
        }

        // 插入成功后 XInput 可能尚未就绪，此时首个快照会被驱动初值覆盖。
        // 只在原生手柄线程创建时等待，返回后由队列重新检查槽位和撤权。
        const auto deadline = GetTickCount64() + 50;
        ULONG player = 0;
        XINPUT_STATE state{};
        while (VIGEM_SUCCESS(vigem_target_x360_get_user_index(
                   vigem_client, pad, &player)) &&
               player < XUSER_MAX_COUNT &&
               XInputGetState(player, &state) != ERROR_SUCCESS &&
               GetTickCount64() < deadline) {
          Sleep(1);
        }
      }
      CPPLOG_INFO("GAMEPAD", "Game controller created in slot %d", i + 1);
      return i + 1;
    }
  }

  CPPLOG_WARN("GAMEPAD", "No available game controller slot");
  return -1;
}

bool GameControllerManager::UpdateNative(int id, XUSB_REPORT report) {
  std::lock_guard<std::recursive_mutex> lock(devices);
  if (id < 1 || id > 4 || !native_slots[id - 1] || !controllers[id - 1]) return false;
  const auto status = vigem_target_x360_update(vigem_client, controllers[id - 1], report);
  if (VIGEM_SUCCESS(status)) return true;
  CPPLOG_ERROR("GAMEPAD", "Native game controller update failed: 0x%X",
               static_cast<unsigned int>(status));
  return false;
}

bool GameControllerManager::RemoveGameController(int id, bool native) {
  std::lock_guard<std::recursive_mutex> lock(devices);
  if (id < 1 || id > 4 || native_slots[id - 1] != native) {
    CPPLOG_WARN("GAMEPAD", "Invalid game controller slot: %d", id);
    return false;
  }

  int index = id - 1;
  if (controllers[index] != nullptr) {
    const bool had_rumble = rumble_contexts[index].registered;
    if (had_rumble) {
      UnregisterRumble(controllers[index], rumble_contexts[index]);
    }
    const auto pir = vigem_target_remove(vigem_client, controllers[index]);
    //
    // Error handling
    //
    if (!VIGEM_SUCCESS(pir)) {
        CPPLOG_ERROR("GAMEPAD", "Game controller removal failed: 0x%X",
                     static_cast<unsigned int>(pir));
        const auto& context = rumble_contexts[index];
        if (!native && had_rumble && !SubscribeRumble(id, context.token, context.window, context.message, context.owner)) {
          CPPLOG_WARN("GAMEPAD", "Unable to restore gamepad rumble notification");
        }
        return false;
    }
    vigem_target_free(controllers[index]);
    controllers[index] = nullptr;
    native_slots[index] = false;
    CPPLOG_INFO("GAMEPAD", "Game controller removed from slot %d", id);
    return true;
  }

  CPPLOG_WARN("GAMEPAD", "Game controller slot %d is already empty", id);
  return false;
}

bool GameControllerManager::DoControllerAction(int id, std::string& action) {
    std::lock_guard<std::recursive_mutex> lock(devices);
    if (id < 1 || id > 4 || native_slots[id - 1] || controllers[id - 1] == nullptr) {
        CPPLOG_WARN("GAMEPAD", "Cannot update unavailable game controller slot: %d", id);
        return false;
    }
    std::istringstream iss(action);

    _XINPUT_GAMEPAD gamepad;

    iss >> gamepad.wButtons;
    int nextparam;
    iss >> nextparam;
    gamepad.bLeftTrigger = (BYTE)nextparam;
    iss >> nextparam;
    gamepad.bRightTrigger = (BYTE)nextparam;

    iss >> gamepad.sThumbLX;
    iss >> gamepad.sThumbLY;
    iss >> gamepad.sThumbRX;
    iss >> gamepad.sThumbRY;

    const auto pir = vigem_target_x360_update(
        vigem_client, controllers[id - 1],
        *reinterpret_cast<XUSB_REPORT*>(&gamepad));

    if (!VIGEM_SUCCESS(pir)) {
        CPPLOG_ERROR("GAMEPAD", "Game controller update failed: 0x%X",
                     static_cast<unsigned int>(pir));
        return false;
    }
    return true;
}
