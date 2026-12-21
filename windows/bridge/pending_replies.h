#pragma once
#include <windows.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include "reply_table.h"

namespace hardware_simulator {

// Platform-thread only. Workers never capture a messenger or MethodResult.
class PendingReplies {
 public:
  using Result = flutter::MethodResult<flutter::EncodableValue>;
  explicit PendingReplies(std::function<bool()> available);
  ~PendingReplies();
  PendingReplies(const PendingReplies&) = delete;
  PendingReplies& operator=(const PendingReplies&) = delete;
  void Run(std::unique_ptr<Result> result, bool (*operation)());

 private:
  static LRESULT CALLBACK Receive(HWND, UINT, WPARAM, LPARAM, UINT_PTR, DWORD_PTR);
  std::function<bool()> available_;
  ReplyTable<Result> replies_;
  HWND window_ = nullptr;
};

}  // namespace hardware_simulator
