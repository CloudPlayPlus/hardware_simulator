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
    } else if (std::holds_alternative<RelativeMove>(packet)) {
      events.push_back(600 + screen);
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
  rx(b, {4, 2, 0, 0, 128, 63, 0, 0, 0, 0});
  rx(b, {8, 1, 1});
  rx(b, {8, 1, 1});
  auto old = barrier(b);
  assert((events == std::vector<int>{41, -41, 13, -13, 608, 508, 300}));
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
          std::vector<int>{162, -162, 91, 32, -32, -91, 162, -162}));
  // 同一物理修饰键由通用键码和左键码分别持有，右键仍然独立。
  const auto alias = inputs.Open();
  inputs.Configure(alias, {2, 0, 0, false});
  const auto start = events.size();
  rx(source, {16, 16, 1});
  rx(alias, {16, 160, 1});
  rx(alias, {16, 161, 1});
  drain(alias);
  inputs.Close(source);
  Wait([&] { return inputs.Probe(source, 0) < 0; });
  assert(events.size() == start + 2);
  rx(alias, {16, 160, 0});
  rx(alias, {16, 161, 0});
  drain(alias);
  assert((std::vector<int>(events.begin() + start, events.end()) ==
          std::vector<int>{160, 161, -160, -161}));
  inputs.Close(alias);

  const auto c = inputs.Open();
  inputs.Configure(c, {2, 0, 0, false});
  rx(c, {16, 80, 1});
  barrier(c);
  for (size_t n = 0; n <= Dispatcher::kLimit; ++n) rx(c, {16, 77, 1});
  Wait([&] { return inputs.Probe(c, 0) < 0; });
  assert(events.back() == -80);
}
