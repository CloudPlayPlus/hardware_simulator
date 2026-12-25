#include "../bridge/reply_table.h"
#include "../input/dispatch_policy.h"
#include "../input/repeat_monitor.h"
#include "../input/runtime_lease.h"
#include <cstdlib>
#include <future>
#include <iostream>
#include <vector>

#define CHECK(expr) do { if (!(expr)) { std::cerr << #expr << std::endl; std::abort(); } } while (0)
using namespace hardware_simulator;
using namespace std::chrono_literals;

void Routing() {
  int queued = 0, local = 0, retries = 0;
  auto accepted = [&] { ++queued; return true; };
  auto rejected = [&] { ++queued; return false; };
  auto sent = [&] { ++local; return true; };
  auto failed = [&] { ++local; return false; };
  auto fallback = [&] { ++retries; return false; };
  CHECK(DispatchInput(false, accepted, failed, fallback) == DispatchResult::queued);
  CHECK(queued == 1 && local == 0 && retries == 0);
  CHECK(DispatchInput(true, accepted, failed, fallback) == DispatchResult::failed);
  CHECK(queued == 1 && local == 1 && retries == 0);
  CHECK(DispatchInput(true, accepted, sent, fallback) == DispatchResult::local);
  CHECK(queued == 1 && local == 2 && retries == 0);
  CHECK(DispatchInput(false, rejected, sent, fallback) == DispatchResult::failed);
  CHECK(queued == 2 && local == 2 && retries == 1);
  CHECK(DispatchInput(false, rejected, failed, sent) == DispatchResult::local);
  CHECK(queued == 3 && local == 3 && retries == 1);
}

void RepeatAndClear() {
  RepeatState state;
  const RepeatState::Clock::time_point start{};
  state.keys[1] = state.keys[2] = {true, start};
  state.last_key = 2;
  state.touches[7] = state.touches[9] = {true, 0.5, 0.25, 3, start};
  std::vector<int> keys;
  int touches = 0;
  auto tick = [&](auto elapsed) {
    state.Tick(start + elapsed, [&](uint16_t k) { keys.push_back(k); },
               [&](uint32_t, const TouchState&) { ++touches; });
  };
  tick(299ms);
  CHECK(keys.empty() && touches == 0);
  tick(300ms);
  tick(499ms);
  CHECK(keys.empty() && touches == 2);
  tick(500ms);
  tick(550ms);
  CHECK(keys == std::vector<int>({2, 2}) && touches == 2);
  state.enabled = false;
  tick(600ms);
  CHECK(keys.size() == 2 && touches == 2);
  state.enabled = true;
  int key_ups = 0, touch_ups = 0;
  for (int i = 0; i < 2; ++i) {
    state.Release([&](uint16_t k) {
      CHECK(state.keys.erase(k) == 1);
      ++key_ups;
    }, [&](uint32_t id, const TouchState& held) {
      CHECK(state.touches.erase(id) == 1);
      CHECK(held.screenId == 3 && held.y == 0.25);
      ++touch_ups;
    });
  }
  tick(2s);
  CHECK(key_ups == 2 && touch_ups == 2 && keys.size() == 2 && touches == 2);
}

struct CountedRuntime {
  inline static int starts = 0, stops = 0;
  CountedRuntime() { ++starts; }
  ~CountedRuntime() { ++stops; }
  int events = 0;
};

void Engines(bool first_leaves) {
  using Lease = RuntimeLease<CountedRuntime>;
  const int before = CountedRuntime::starts;
  auto a = std::make_unique<Lease>();
  auto b = std::make_unique<Lease>();
  ++(*a)->events;
  CHECK((*b)->events == 1 && CountedRuntime::starts == before + 1);
  if (!first_leaves) a.swap(b);
  a.reset();
  CHECK(++(*b)->events == 2 && CountedRuntime::stops == before);
  b.reset();
  CHECK(CountedRuntime::stops == before + 1);
}

int main() {
  std::promise<void> started;
  auto running = started.get_future();
  std::atomic<int> ticks{0};
  {
    RepeatMonitor monitor([&] { if (++ticks == 1) started.set_value(); });
    CHECK(running.wait_for(2s) == std::future_status::ready);
  }
  CHECK(ticks > 0);
  Routing();
  RepeatAndClear();
  Engines(true);
  Engines(false);
  ReplyTable<int> a, b;
  const auto old = a.Add(std::make_unique<int>(1));
  a.Clear();
  const auto current = b.Add(std::make_unique<int>(2));
  CHECK(!a.Take(old) && !b.Take(old));
  CHECK(*b.Take(current) == 2 && !b.Take(current));
}
