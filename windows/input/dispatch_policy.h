#pragma once
#include <future>

namespace hardware_simulator {

// A successful enqueue is final. Only the local path can retry.
// The first retry runs on a fresh thread, subsequent ones require a desktop change.
template<class Send, class Sync>
void SendWithDesktopRetry(Send send, Sync sync) {
  if (send()) return;
  std::async(std::launch::async, [send, sync] {
    decltype(sync()) previous{};
    while (!send()) {
      const auto current = sync();
      if (current == previous) break;
      previous = current;
    }
  }).wait();
}

template<class Send, class Sync>
bool SendWithDesktopRetryResult(Send send, Sync sync) {
  return std::async(std::launch::async, [send, sync] {
    if (send()) return true;
    decltype(sync()) previous{};
    while (true) {
      const auto current = sync();
      if (current == previous) return send();
      previous = current;
      if (send()) return true;
    }
  }).get();
}

template<class Queue, class Send, class Sync>
bool DispatchInput(bool reseed, Queue queue, Send local, Sync sync) {
  if (reseed) {
    local();
    return false;
  }
  if (queue()) return true;
  SendWithDesktopRetry(local, sync);
  return false;
}

}  // namespace hardware_simulator
