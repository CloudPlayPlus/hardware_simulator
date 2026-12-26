#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../dispatcher.h"
#include "../../../windows/input/host_keyboard.h"

#include <cassert>
#include <chrono>
#include <condition_variable>
#include <cstring>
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

void TestMoves(bool coalesce) {
  std::promise<void> entered, resume;
  auto unblock = resume.get_future();
  std::vector<int> events;
  Dispatcher d([&](int, int, const Packet& p) {
    if (auto m = std::get_if<AbsoluteMove>(&p)) {
      events.push_back(static_cast<int>(m->x * 16));
      if (events.size() == 1) {
        entered.set_value();
        unblock.wait();
      }
    } else if (auto b = std::get_if<MouseButton>(&p)) {
      events.push_back(b->down ? 100 : -100);
    } else if (std::holds_alternative<RelativeMove>(p)) {
      events.push_back(200);
    } else if (std::holds_alternative<Scroll>(p)) {
      events.push_back(300);
    } else if (auto k = std::get_if<Key>(&p)) {
      events.push_back(k->down ? 400 : -400);
    }
  });
  const int a = d.Open(coalesce), b = d.Open();
  d.Configure(a, {2});
  d.Configure(b, {2});
  auto move = [&](int n, int id, uint8_t screen = 0) {
    uint8_t bytes[10] = {2, screen};
    const float x = n / 16.0f;
    std::memcpy(bytes + 2, &x, sizeof(x));
    assert(d.Receive(id, bytes, sizeof(bytes), true) < 0);
  };
  auto other = [&](std::initializer_list<uint8_t> data) {
    return d.Receive(a, data.begin(), data.size(), true);
  };
  move(1, a);
  assert(entered.get_future().wait_for(3s) == std::future_status::ready);
  move(2, a);
  move(3, a);
  other({8, 1, 1});
  move(4, a);
  move(5, a);
  other({8, 1, 0});
  move(6, a);
  move(7, b);
  move(8, a);
  move(9, a, 1);
  move(10, a);
  other({5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0});
  move(11, a);
  other({16, 65, 1});
  move(12, a);
  other({16, 65, 0});
  other({4, 0, 0, 0, 0, 0, 0, 0, 0, 0});
  other({4, 0, 0, 0, 0, 0, 0, 0, 0, 0});
  move(13, a);
  const auto ticket = other({11});
  move(14, a);
  move(15, a);
  Snapshot snapshot;
  d.Probe(a, 0, &snapshot, true);
  assert(snapshot.counts.in_flight &&
         snapshot.counts.coalesced == (coalesce ? 3 : 0));
  resume.set_value();
  Wait([&] { return d.Probe(a, ticket) == 1; });
  assert(events.back() == 13);
  d.Complete(a, ticket);
  Wait([&] {
    return d.Probe(a, 0, &snapshot, true) == 1 && snapshot.x == 15 / 16.0f;
  });
  const auto& c = snapshot.counts;
  assert(c.abs_received == 13 && c.abs_processed == 13 - c.coalesced);
  assert(c.depth == 0 && !c.in_flight && c.total95 >= c.total50 &&
         c.wait95 >= c.wait50);
  assert((events ==
          (coalesce ? std::vector<int>{1, 3, 100, 5, -100, 6, 7, 8, 10, 300, 11,
                                       400, 12, -400, 200, 200, 13, 15}
                    : std::vector<int>{1,  2,    3,   100, 4,   5,  -100,
                                       6,  7,    8,   10,  300, 11, 400,
                                       12, -400, 200, 200, 13,  14, 15})));
  if (!coalesce) return;
  const auto gate = other({11});
  for (int i = 0; i < 8000; ++i) move(i % 16, a);
  d.Probe(a, 0, &snapshot);
  assert(snapshot.counts.depth <= 2 && snapshot.counts.coalesced == 8002);
  d.Configure(a, {2, 1, 9});
  assert(d.Probe(a, gate) < 0);
  move(10, a, 1);
  Wait([&] {
    return d.Probe(a, 0, &snapshot) == 1 && snapshot.x == 10 / 16.0f;
  });
  assert(events.back() == 10 && snapshot.moves == 1);
}

void TestOrderedFallback() {
  std::vector<int> events;
  Dispatcher d([&](int, int screen, const Packet& p) {
    if (auto b = std::get_if<MouseButton>(&p))
      events.push_back(b->down ? 1 : -1);
    if (std::holds_alternative<AbsoluteMove>(p)) events.push_back(screen);
    if (auto key = std::get_if<Key>(&p)) events.push_back(key->code);
  });
  const int a = d.Open(), b = d.Open();
  d.Configure(a, {2, 2, 42});
  d.Configure(b, {2, 2, 43});
  auto rx = [&](int id, std::initializer_list<uint8_t> bytes) {
    return d.Receive(id, bytes.begin(), bytes.size(), true);
  };
  auto gate = [&](int id, uint8_t type) {
    auto ticket = rx(id, {type});
    assert(ticket > 0);
    Wait([&] { return d.Probe(id, ticket) == 1; });
    return ticket;
  };
  auto source = gate(a, 23);
  rx(a, {16, 17, 1});
  assert(events.empty());
  d.Complete(a, source);
  auto touch = gate(a, 11);
  rx(a, {16, 17, 0});
  d.Fallback(a, touch, {0.3f, 0.5f, 1, false});
  auto pen = gate(a, 13);
  assert((events == std::vector<int>{17, 42, 1, 17}));
  d.Fallback(a, pen, {0.3f, 0.5f, 1, true});
  rx(b, {8, 1, 1});
  auto up = gate(a, 11);
  d.Fallback(a, up, {0.3f, 0.5f, -1, false});
  auto stale = gate(a, 13);
  d.Configure(a, {0, 2, 42});
  d.Fallback(a, stale, {0.3f, 0.5f, -1, true});
  Wait([&] { return d.Probe(a, 0) == 1; });
  rx(b, {8, 1, 0});
  gate(b, 23);
  assert((events == std::vector<int>{17, 42, 1, 17, 42, 42, -1}));
}

int main() {
  TestOrderedFallback();
  TestMoves(false);
  TestMoves(true);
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
  }, nullptr, hardware_simulator::WindowsHostKeyboard());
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
