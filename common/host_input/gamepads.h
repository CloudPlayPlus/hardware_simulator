#pragma once
#include <array>
#include <atomic>
#include <functional>
#include <memory>
#include <thread>

#include "input_packet.h"

namespace hardware_simulator::host_input {

// 从调度器领取快照后独立执行设备调用。回调不持有插件或设备的裸指针。
class Gamepads {
 public:
  using Rumble = std::function<void(uint8_t, uint8_t)>;
  using Feedback = std::array<uint8_t, 6>;
  struct Backend {
    std::function<int(Rumble)> create;
    std::function<bool(int, const Gamepad&)> update;
    std::function<bool(int)> remove;
    std::function<bool(int, const Feedback&)> feedback;
  };
  explicit Gamepads(Backend backend);
  ~Gamepads();
  void Submit(int id, const Gamepad& value,
              const std::shared_ptr<std::atomic<bool>>& failed);
  void Reset(int id);
  bool Releasing(int id);

 private:
  struct State;
  void Run();
  Backend backend_;
  std::shared_ptr<State> state_;
  std::thread worker_;
};

}  // namespace hardware_simulator::host_input
