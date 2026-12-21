#pragma once
#include <atomic>
#include <cstdint>
#include <map>
#include <memory>

namespace hardware_simulator {

template<class Result>
class ReplyTable {
 public:
  uintptr_t Add(std::unique_ptr<Result> result) {
    const auto id = ++sequence_;
    entries_.emplace(id, std::move(result));
    return id;
  }
  std::unique_ptr<Result> Take(uintptr_t id) {
    auto entry = entries_.extract(id);
    return entry.empty() ? nullptr : std::move(entry.mapped());
  }
  void Clear() { entries_.clear(); }

 private:
  inline static std::atomic<uintptr_t> sequence_{0};
  std::map<uintptr_t, std::unique_ptr<Result>> entries_;
};

}  // namespace hardware_simulator
