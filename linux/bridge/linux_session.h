#pragma once

#include <flutter_linux/flutter_linux.h>

#include <memory>
#include <set>

#include "../capture/linux_edit_focus.h"
#include "../gamepad/linux_gamepads.h"
#include "../display/linux_gamescope_pointer.h"
#include "../capture/linux_immersive_input.h"
#include "../capture/linux_pointer_capture.h"

// All callbacks run on the GLib platform context. The method channel owns
// its handler, so this binding holds only a borrowed pointer.
struct LinuxChannelBinding {
  FlMethodChannel* channel;
  uint64_t relative_sender = 0;
  bool (*send_relative)(uint64_t, double, double) = nullptr;
};

class LinuxSession {
 public:
  LinuxSession(FlMethodChannel* channel, FlView* view);
  ~LinuxSession();
  FlMethodResponse* input(const char* method, FlValue* args);
  FlMethodResponse* capture(const char* method, FlValue* args);
  FlMethodResponse* gamepad(const char* method, FlValue* args);
  bool text(FlMethodCall* call);
  std::weak_ptr<LinuxChannelBinding> callbacks() const { return binding_; }

 private:
  void inspect_focus(int64_t request);
  std::set<int> native_inputs_;
  std::shared_ptr<LinuxChannelBinding> binding_;
  LinuxEditFocus edit_focus;
  LinuxGamepads gamepads;
  std::unique_ptr<LinuxGamescopePointer> gamescope_pointer;
  std::unique_ptr<LinuxPointerCapture> pointer_capture;
  std::unique_ptr<LinuxImmersiveInput> immersive_input;
};
