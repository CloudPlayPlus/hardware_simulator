#ifndef GAME_CONTROLLER_MANAGER_H
#define GAME_CONTROLLER_MANAGER_H

#include <array>
#include <functional>
#include <memory>
#include <string>

#include <windows.h>
#include <ViGEm/Client.h>

class GameControllerManager {
public:
  using Rumble = std::function<void(uint8_t, uint8_t)>;
  static int CreateGameController(Rumble native = {});
  static bool RemoveGameController(int id, bool native = false);
  static bool UpdateNative(int id, XUSB_REPORT report);
  static bool SubscribeRumble(int id, int token, HWND window, UINT message, uintptr_t owner);
  static bool ResolveRumble(uintptr_t owner, WPARAM cookie, int& id, int& token);
  static void StopRumbleNotifications(uintptr_t owner);
  static bool DoControllerAction(int id, std::string& action);

private:
  static int InitializeVigem();

  static PVIGEM_CLIENT vigem_client;
  static bool initialized;
  static std::array<PVIGEM_TARGET, 4> controllers;
};

#endif // GAME_CONTROLLER_MANAGER_H
