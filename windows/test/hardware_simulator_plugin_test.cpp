#include <windows.h>
#include <UIAutomation.h>
#include <flutter/method_call.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <gtest/gtest.h>

#include <memory>
#include <string>
#include <variant>

#include "hardware_simulator_plugin.h"
#include "bridge/pending_replies.h"
#include "../cursor/cursor_monitor.h"
#include "../input/trackpad_scroll_accumulator.h"
#include "../capture/windows_editing_event_monitor.h"
#include "../input/windows_text_input_injector.h"

uint32_t CursorBitmapHash(const uint32_t* pixels, int pixel_count,
    uint32_t width, uint32_t height, uint32_t hotx, uint32_t hoty,
    uint32_t system_cursor_id, float source_device_pixel_ratio);
std::vector<uint8_t> EncodeCursorBitmapFrame(const uint32_t* pixels,
    uint32_t width, uint32_t height, uint32_t hotx, uint32_t hoty,
    uint32_t hash, uint32_t system_cursor_id,
    float source_device_pixel_ratio);
bool ShouldSyncCursorImage(HCURSOR cursor, HCURSOR previous_cursor);
void BindCursorSourceDevicePixelRatio(long long callback_id,
    float source_device_pixel_ratio);
float CursorSourceDevicePixelRatioForCallback(long long callback_id);
void UnbindCursorSourceDevicePixelRatio(long long callback_id);

#include "bridge/notification_window.h"

static std::vector<std::wstring> notifications;
void NotificationWindow::Show(const std::wstring& message) {
  notifications.push_back(message);
}

namespace hardware_simulator {
namespace test {

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;
using flutter::MethodCall;
using flutter::MethodResultFunctions;

}  // namespace

class RecordingMessenger : public flutter::BinaryMessenger {
 public:
  void Send(const std::string&, const uint8_t*, size_t,
            flutter::BinaryReply) const override {
    ++sent;
    if (on_send) on_send();
  }
  void SetMessageHandler(const std::string&, flutter::BinaryMessageHandler) override {}
  std::function<void()> on_send;
  mutable int sent = 0;
};

TEST(HardwareSimulatorPlugin, DetachedEngineDropsEventsAndReleasesHooks) {
  RecordingMessenger messenger;
  bool available = true;
  ASSERT_EQ(CursorMonitor::Global_HOOK, nullptr);
  {
    HardwareSimulatorPlugin plugin(&messenger, [&] { return available; });
    const auto call = [&](const char* method, int id) {
      EncodableMap args{
          {EncodableValue("callbackID"), EncodableValue(id)},
          {EncodableValue("hookAll"), EncodableValue(false)}};
      bool success = false;
      plugin.HandleMethodCall(
          MethodCall(method, std::make_unique<EncodableValue>(args)),
          std::make_unique<MethodResultFunctions<>>(
              [&](const EncodableValue*) { success = true; }, nullptr, nullptr));
      EXPECT_TRUE(success);
    };
    call("addDisplayCountChangedCallback", 101);
    HardwareSimulatorPlugin::notifyDisplayCountChanged(2);
    EXPECT_EQ(messenger.sent, 1);
    call("hookCursorImage", 101);
    call("hookCursorPosition", 101);
    ASSERT_NE(CursorMonitor::Global_HOOK, nullptr);

    // Simulate engine detachment inside an outstanding send. Nested callbacks
    // must not use the channel, even before the plugin destructor starts.
    messenger.sent = 0;
    messenger.on_send = [&] {
      if (!available) return;
      available = false;
      HardwareSimulatorPlugin::notifyDisplayCountChanged(1);
      call("hookCursorImage", 102);
      call("hookCursorPosition", 102);
    };
    plugin.OnKeyBlocked(VK_ESCAPE, true);
    messenger.on_send = nullptr;
    EXPECT_FALSE(available);
    EXPECT_EQ(messenger.sent, 1);
    messenger.sent = 0;
    call("unhookCursorImage", 101);
    call("unhookCursorPosition", 101);
    EXPECT_NE(CursorMonitor::Global_HOOK, nullptr);
    EXPECT_EQ(messenger.sent, 0);
  }
  EXPECT_EQ(CursorMonitor::Global_HOOK, nullptr);
  HardwareSimulatorPlugin::notifyDisplayCountChanged(2);
  EXPECT_EQ(messenger.sent, 0);
}

TEST(HardwareSimulatorPlugin, WorkerRepliesOnPlatformThreadAndDropsDetachedResults) {
  const auto platform = GetCurrentThreadId();
  int delivered = 0;
  int checks = 0;
  bool available = true;
  PendingReplies replies([&] { ++checks; return available; });
  auto submit = [&] {
    replies.Run(std::make_unique<MethodResultFunctions<>>(
        [&](const EncodableValue* result) {
          EXPECT_EQ(GetCurrentThreadId(), platform);
          EXPECT_TRUE(result && std::get<bool>(*result));
          ++delivered;
        }, nullptr, nullptr), [] { return true; });
  };
  auto pump = [&](int target) {
    const auto deadline = GetTickCount64() + 3000;
    while (checks < target && GetTickCount64() < deadline) {
      MSG msg{};
      if (PeekMessageW(&msg, nullptr, 0xC000, 0xFFFF, PM_REMOVE)) DispatchMessageW(&msg);
      else Sleep(1);
    }
    EXPECT_EQ(checks, target);
  };
  submit();
  EXPECT_EQ(delivered, 0);
  pump(1);
  EXPECT_EQ(delivered, 1);
  submit();
  available = false;
  pump(2);
  EXPECT_EQ(delivered, 1);
}

TEST(HardwareSimulatorPlugin, SameCallbackIdSurvivesEitherEngineExiting) {
  for (bool first_leaves : {true, false}) {
    RecordingMessenger first, second;
    auto a = std::make_unique<HardwareSimulatorPlugin>(&first, [] { return true; });
    auto b = std::make_unique<HardwareSimulatorPlugin>(&second, [] { return true; });
    for (auto* plugin : {a.get(), b.get()}) {
      EncodableMap args{{EncodableValue("callbackID"), EncodableValue(1)}};
      plugin->HandleMethodCall(
          MethodCall("addDisplayCountChangedCallback", std::make_unique<EncodableValue>(args)),
          std::make_unique<MethodResultFunctions<>>(nullptr, nullptr, nullptr));
    }
    HardwareSimulatorPlugin::notifyDisplayCountChanged(2);
    EXPECT_EQ(first.sent, 1);
    EXPECT_EQ(second.sent, 1);
    if (first_leaves) a.reset();
    else b.reset();
    HardwareSimulatorPlugin::notifyDisplayCountChanged(1);
    EXPECT_EQ(first.sent, first_leaves ? 1 : 2);
    EXPECT_EQ(second.sent, first_leaves ? 2 : 1);
  }
}

TEST(HardwareSimulatorPlugin, ShowNotificationRepliesExactlyOnce) {
  HardwareSimulatorPlugin plugin;
  notifications.clear();
  int replies = 0;
  EncodableMap args{{EncodableValue("content"), EncodableValue("test message")}};
  plugin.HandleMethodCall(
      MethodCall("showNotification", std::make_unique<EncodableValue>(args)),
      std::make_unique<MethodResultFunctions<>>(
          [&](const EncodableValue* value) {
            EXPECT_EQ(value, nullptr);
            ++replies;
          }, nullptr, nullptr));
  EXPECT_EQ(replies, 1);
  ASSERT_EQ(notifications.size(), 1u);
  EXPECT_EQ(notifications.front(), L"test message");
}

TEST(HardwareSimulatorPlugin, GetPlatformVersion) {
  HardwareSimulatorPlugin plugin;
  // Save the reply value from the success callback.
  std::string result_string;
  plugin.HandleMethodCall(
      MethodCall("getPlatformVersion", std::make_unique<EncodableValue>()),
      std::make_unique<MethodResultFunctions<>>(
          [&result_string](const EncodableValue* result) {
            result_string = std::get<std::string>(*result);
          },
          nullptr, nullptr));

  // Since the exact string varies by host, just ensure that it's a string
  // with the expected format.
  EXPECT_TRUE(result_string.rfind("Windows ", 0) == 0);
}

TEST(CursorEncoding, PreservesSystemCursorMetadataAndHashIdentity) {
  const uint32_t pixels[] = {0xFF112233};
  const auto custom_hash = CursorBitmapHash(pixels, 1, 1, 1, 0, 0, 0, 2.0f);
  const auto system_hash =
      CursorBitmapHash(pixels, 1, 1, 1, 0, 0, 32513, 2.0f);
  const auto different_dpr_hash =
      CursorBitmapHash(pixels, 1, 1, 1, 0, 0, 32513, 1.0f);

  EXPECT_NE(custom_hash, system_hash);
  EXPECT_NE(system_hash, different_dpr_hash);
  const auto frame = EncodeCursorBitmapFrame(
      pixels, 1, 1, 0, 0, system_hash, 32513, 2.0f);
  ASSERT_EQ(frame.size(), 33u);
  EXPECT_EQ(frame[0], 9);
  EXPECT_EQ(frame[21], 0x01);
  EXPECT_EQ(frame[22], 0x7F);
  EXPECT_EQ(frame[23], 0x00);
  EXPECT_EQ(frame[24], 0x00);
  EXPECT_EQ(frame[25], 0x00);
  EXPECT_EQ(frame[26], 0x00);
  EXPECT_EQ(frame[27], 0x00);
  EXPECT_EQ(frame[28], 0x40);
}

TEST(CursorEncoding, ResendsOnlyWhenCursorHandleChanges) {
  const auto cursor = reinterpret_cast<HCURSOR>(1);
  EXPECT_FALSE(ShouldSyncCursorImage(cursor, cursor));
  EXPECT_TRUE(ShouldSyncCursorImage(reinterpret_cast<HCURSOR>(2), cursor));
}

TEST(CursorEncoding, RebindsScaleForSequentialCallbackRegistrations) {
  constexpr long long callback_id = 42;

  BindCursorSourceDevicePixelRatio(callback_id, 1.0f);
  EXPECT_FLOAT_EQ(CursorSourceDevicePixelRatioForCallback(callback_id), 1.0f);
  UnbindCursorSourceDevicePixelRatio(callback_id);

  BindCursorSourceDevicePixelRatio(callback_id, 2.0f);
  EXPECT_FLOAT_EQ(CursorSourceDevicePixelRatioForCallback(callback_id), 2.0f);
  UnbindCursorSourceDevicePixelRatio(callback_id);
}

TEST(PointerCoordinates, PreservesNegativeVirtualDesktopOrigin) {
  const RECT left_monitor = {-1920, 0, 0, 1080};
  const auto left_center =
      NormalizedPointOnMonitor(left_monitor, 0.5, 0.5);

  ASSERT_TRUE(left_center.has_value());
  EXPECT_EQ(left_center->x, -960);
  EXPECT_EQ(left_center->y, 540);

  const RECT upper_monitor = {0, -1200, 1920, 0};
  const auto upper_center =
      NormalizedPointOnMonitor(upper_monitor, 0.5, 0.5);

  ASSERT_TRUE(upper_center.has_value());
  EXPECT_EQ(upper_center->x, 960);
  EXPECT_EQ(upper_center->y, -600);
}

TEST(PointerCoordinates, ResolvesRawScreenIdsWithGaps) {
  const std::vector<MonitorInfo> monitors = {
      {{0, 0, 1920, 1080}, true, 0},
      {{1920, 0, 4480, 1440}, false, 3},
  };

  const auto second = MonitorRectForScreenId(monitors, 3);
  ASSERT_TRUE(second.has_value());
  EXPECT_EQ(second->left, 1920);
  EXPECT_EQ(second->right, 4480);
  EXPECT_FALSE(MonitorRectForScreenId(monitors, 1).has_value());
}

TEST(PointerCoordinates, ClampsNormalizedPointToMonitorBounds) {
  const RECT monitor = {-1920, 0, 0, 1080};
  const auto point = NormalizedPointOnMonitor(monitor, 2.0, -1.0);

  ASSERT_TRUE(point.has_value());
  EXPECT_EQ(point->x, -1);
  EXPECT_EQ(point->y, 0);
}

TEST(TrackpadScrollAccumulator, PreservesIntegralInputDistance) {
  TrackpadScrollAccumulator accumulator(12000);

  EXPECT_EQ(accumulator.Convert(1, false), 1);
  EXPECT_EQ(accumulator.Convert(1, false), 1);
  EXPECT_EQ(accumulator.Convert(1, false), 1);
  EXPECT_EQ(accumulator.Convert(1, false), 1);
  EXPECT_EQ(accumulator.Convert(1, false), 1);
}

TEST(TrackpadScrollAccumulator, CarriesSubunitFramesPerAxis) {
  TrackpadScrollAccumulator horizontal(12000);
  TrackpadScrollAccumulator vertical(12000);

  for (int i = 0; i < 9; ++i) {
    EXPECT_EQ(horizontal.Convert(0.1, false), 0);
  }
  EXPECT_EQ(horizontal.Convert(0.1, false), 1);
  EXPECT_EQ(vertical.Convert(1, true), -1);
  EXPECT_EQ(vertical.Convert(1, true), -1);
  EXPECT_EQ(vertical.Convert(1, true), -1);
  EXPECT_EQ(vertical.Convert(1, true), -1);
  EXPECT_EQ(vertical.Convert(1, true), -1);
}

TEST(WindowsTextInputInjector, BuildsUnicodeKeyPairs) {
  std::vector<INPUT> inputs;

  ASSERT_TRUE(BuildWindowsUnicodeTextInputs("A\xE4\xBD\xA0", &inputs));
  ASSERT_EQ(inputs.size(), 4u);
  EXPECT_EQ(inputs[0].type, INPUT_KEYBOARD);
  EXPECT_EQ(inputs[0].ki.wVk, 0);
  EXPECT_EQ(inputs[0].ki.wScan, L'A');
  EXPECT_EQ(inputs[0].ki.dwFlags, KEYEVENTF_UNICODE);
  EXPECT_EQ(inputs[1].ki.wScan, L'A');
  EXPECT_EQ(inputs[1].ki.dwFlags, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP);
  EXPECT_EQ(inputs[2].ki.wScan, 0x4F60);
  EXPECT_EQ(inputs[2].ki.dwFlags, KEYEVENTF_UNICODE);
  EXPECT_EQ(inputs[3].ki.wScan, 0x4F60);
  EXPECT_EQ(inputs[3].ki.dwFlags, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP);
}

TEST(WindowsTextInputInjector, PreservesSurrogatePairs) {
  std::vector<INPUT> inputs;

  ASSERT_TRUE(
      BuildWindowsUnicodeTextInputs("\xF0\x9F\x91\x8B", &inputs));
  ASSERT_EQ(inputs.size(), 4u);
  EXPECT_EQ(inputs[0].ki.wScan, 0xD83D);
  EXPECT_EQ(inputs[1].ki.wScan, 0xD83D);
  EXPECT_EQ(inputs[2].ki.wScan, 0xDC4B);
  EXPECT_EQ(inputs[3].ki.wScan, 0xDC4B);
}

TEST(WindowsTextInputInjector, RejectsInvalidOrUnsafeTextAtomically) {
  std::vector<INPUT> inputs(1);
  const std::vector<INPUT> original = inputs;

  EXPECT_FALSE(BuildWindowsUnicodeTextInputs("", &inputs));
  EXPECT_EQ(inputs.size(), original.size());
  EXPECT_FALSE(BuildWindowsUnicodeTextInputs("line\nfeed", &inputs));
  EXPECT_EQ(inputs.size(), original.size());
  EXPECT_FALSE(BuildWindowsUnicodeTextInputs("\x7F", &inputs));
  EXPECT_EQ(inputs.size(), original.size());
  EXPECT_FALSE(BuildWindowsUnicodeTextInputs("\xC3\x28", &inputs));
  EXPECT_EQ(inputs.size(), original.size());
  EXPECT_FALSE(BuildWindowsUnicodeTextInputs(std::string(4097, 'a'), &inputs));
  EXPECT_EQ(inputs.size(), original.size());
}

TEST(WindowsEditingEventMonitor, ClassifiesEditableControls) {
  EXPECT_TRUE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_EditControlTypeId, false, true, false, false, false, false}));
  EXPECT_TRUE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_ComboBoxControlTypeId, false, true, false, false, false, false}));
  EXPECT_FALSE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_ComboBoxControlTypeId, false, false, false, false, false, false}));
  EXPECT_FALSE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_ButtonControlTypeId, false, false, false, false, false, false}));
}

TEST(WindowsEditingEventMonitor, SkipsUnresponsiveWindowAndAcceptsNextWindow) {
  std::promise<HWND> created;
  std::promise<void> release;
  auto resume = release.get_future();
  std::thread blocked([&] {
    HWND window = CreateWindowW(L"STATIC", L"", WS_POPUP, 0, 0, 100, 100,
                                nullptr, nullptr, nullptr, nullptr);
    HWND child = CreateWindowW(L"STATIC", L"", WS_CHILD, 0, 0, 20, 20,
                               window, nullptr, nullptr, nullptr);
    created.set_value(child);
    resume.wait();
    DestroyWindow(window);
  });
  HWND child = created.get_future().get();
  EXPECT_NE(child, nullptr);
  EXPECT_FALSE(CanInspectWindowsTextInputWindow(child));
  release.set_value();
  blocked.join();

  HWND next = CreateWindowW(L"EDIT", L"", WS_POPUP, 0, 0, 100, 100,
                            nullptr, nullptr, nullptr, nullptr);
  ASSERT_NE(next, nullptr);
  EXPECT_TRUE(CanInspectWindowsTextInputWindow(next));
  DestroyWindow(next);
}

TEST(WindowsEditingEventMonitor, FiltersDocumentsAndReadOnlyControls) {
  EXPECT_TRUE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_DocumentControlTypeId, true, false, false, true, false, false}));
  EXPECT_TRUE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_DocumentControlTypeId, true, false, false, false, false, true}));
  EXPECT_FALSE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_DocumentControlTypeId, true, false, false, false, false, false}));
  EXPECT_FALSE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_EditControlTypeId, false, true, false, false, true, false}));
  EXPECT_TRUE(IsWindowsTextInputCandidate(WindowsTextInputTraits{
      UIA_DocumentControlTypeId, true, false, false, true, true, false}));
}

TEST(WindowsEditingEventMonitor, AcceptsFocusedBrowserEditOnlyAtClickPoint) {
  const WindowsTextInputTraits chrome_omnibox{
      UIA_EditControlTypeId, false, false, false, false, false, false};
  const RECT omnibox_bounds = {1158, 560, 2790, 608};

  EXPECT_TRUE(IsWindowsTextInputElementEligible(
      chrome_omnibox, true, true, omnibox_bounds, POINT{1178, 584}));
  EXPECT_FALSE(IsWindowsTextInputElementEligible(
      chrome_omnibox, true, true, omnibox_bounds, POINT{1178, 700}));

  const WindowsTextInputTraits chrome_overlay{
      UIA_PaneControlTypeId, false, false, false, false, false, false};
  EXPECT_FALSE(IsWindowsTextInputElementEligible(
      chrome_overlay, true, false, omnibox_bounds, POINT{1178, 584}));
}

}  // namespace test
}  // namespace hardware_simulator
