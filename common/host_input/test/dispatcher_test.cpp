#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../dispatcher.h"

#include <cassert>
#include <chrono>
#include <condition_variable>
#include <future>
#include <vector>

using namespace hardware_simulator::host_input;
using namespace std::chrono_literals;

template <class F>
void Wait(F done) {
  const auto limit = std::chrono::steady_clock::now() + 3s;
  while (!done()) {
    assert(std::chrono::steady_clock::now() < limit);
    std::this_thread::yield();
  }
}

int main() {
  std::vector<int> events;
  std::promise<void> entered, resume;
  auto unblock = resume.get_future();
  Dispatcher inputs([&](int, int screen, const Packet& packet) {
    if (auto key = std::get_if<Key>(&packet)) {
      events.push_back(key->down ? key->code : -key->code);
      if (key->code == 41 && key->down) {
        entered.set_value();
        unblock.wait();
      }
    } else if (auto b = std::get_if<MouseButton>(&packet)) {
      events.push_back(b->down ? 300 : -300);
    } else if (std::holds_alternative<AbsoluteMove>(packet)) {
      events.push_back(500 + screen);
    }
  });
  auto a = inputs.Open(), b = inputs.Open();
  auto rx = [&](int id, std::initializer_list<uint8_t> bytes) {
    return inputs.Receive(id, bytes.begin(), bytes.size(), true);
  };
  auto barrier = [&](int id) {
    auto ticket = rx(id, {11});
    assert(ticket > 0);
    Wait([&] { return inputs.Probe(id, ticket) == 1; });
    return ticket;
  };
  auto drain = [&](int id) { inputs.Complete(id, barrier(id)); };
  // 默认拒绝；授权、登录窗口和屏幕映射仅来自本机。
  rx(a, {16, 1, 1});
  inputs.Configure(a, {2, 2, 7, false});
  inputs.Configure(b, {1, 2, 8, false});
  assert(rx(a, {0, 0}) == 0);
  assert(rx(a, {16, 41, 1}) < 0);
  assert(entered.get_future().wait_for(3s) == std::future_status::ready);
  rx(a, {16, 42, 1});
  inputs.Configure(a, {0, 2, 7, false});
  resume.set_value();
  Wait([&] { return inputs.Probe(a, 0) == 1; });
  assert((events == std::vector<int>{41, -41}));

  inputs.Configure(a, {2, 2, 7, false});
  auto text = inputs.Receive(a, nullptr, 0, false);
  assert(text > 0);
  rx(a, {16, 13, 1});
  inputs.Complete(a, text + 1);
  rx(b, {16, 13, 1});
  drain(b);
  assert(events.size() == 3 && events.back() == 13);
  Wait([&] { return inputs.Probe(a, text) == 1; });
  inputs.Complete(a, text);
  drain(a);
  inputs.Close(a);
  Wait([&] { return inputs.Probe(a, 0) < 0; });
  assert(events.size() == 3);
  assert(rx(a, {16, 8, 1}) < 0);
  rx(b, {16, 13, 0});
  rx(b, {2, 1, 0, 0, 0, 0, 0, 0, 0, 0});
  rx(b, {2, 2, 0, 0, 0, 0, 0, 0, 0, 0});
  rx(b, {8, 1, 1});
  rx(b, {8, 1, 1});
  auto old = barrier(b);
  assert((events == std::vector<int>{41, -41, 13, -13, 508, 300}));
  inputs.Configure(b, {2, 3, 9, true});
  assert(inputs.Probe(b, old) < 0);
  inputs.Complete(b, old);
  assert(rx(b, {11}) < 0);
  Wait([&] { return inputs.Probe(b, 0) == 1; });
  assert(events.back() == -300);
  assert(rx(b, {23}) < 0);
  inputs.Close(b);

  const int source = inputs.Open();
  inputs.Configure(source, {2, 0, 0, false});
  rx(source, {16, 17, 1});
  rx(source, {23});
  rx(source, {16, 17, 0});
  drain(source);
  assert((std::vector<int>(events.end() - 8, events.end()) ==
          std::vector<int>{17, -17, 91, 32, -32, -91, 17, -17}));
  inputs.Close(source);

  const auto c = inputs.Open();
  inputs.Configure(c, {2, 0, 0, false});
  rx(c, {16, 80, 1});
  barrier(c);
  for (size_t n = 0; n <= Dispatcher::kLimit; ++n) rx(c, {16, 77, 1});
  Wait([&] { return inputs.Probe(c, 0) < 0; });
  assert(events.back() == -80);
}
