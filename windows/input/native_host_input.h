#pragma once

#include <memory>
#include <string>
#include <vector>

namespace hardware_simulator {
class DesktopInputs;

// 每个 Flutter 引擎只清理自己创建的句柄，物理设备由进程内工作线程共享。
class NativeHostInput {
 public:
  ~NativeHostInput();
  int Open(bool coalesce, const std::string& pair = {}, bool gamepad_only = false);

 private:
  std::shared_ptr<DesktopInputs> inputs_;
  std::vector<int> ids_;
};
}  // namespace hardware_simulator
