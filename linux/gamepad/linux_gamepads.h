#pragma once

#include <array>
#include <memory>
#include <string_view>

#include <inputtino/input.hpp>

#include "../../common/host_input/input_packet.h"

class LinuxGamepads {
 public:
  ~LinuxGamepads();
  int create();
  bool remove(int id);
  bool apply(int id, std::string_view action);
  bool apply(int id, const hardware_simulator::host_input::Gamepad& state);

 private:
  inputtino::XboxOneJoypad* get(int id);
  std::array<std::unique_ptr<inputtino::XboxOneJoypad>, 4> controllers_;
};
