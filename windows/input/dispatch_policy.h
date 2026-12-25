#pragma once

namespace hardware_simulator {

enum class DispatchResult { failed, queued, local };

// Reseed packets carry a local-only tag. Neither queue nor retry them.
template<class Queue, class Send, class Fallback>
DispatchResult DispatchInput(bool reseed, Queue queue, Send direct, Fallback fallback) {
  if (!reseed && queue()) return DispatchResult::queued;
  const bool sent = reseed ? direct() : fallback();
  return sent ? DispatchResult::local : DispatchResult::failed;
}

}  // namespace hardware_simulator
