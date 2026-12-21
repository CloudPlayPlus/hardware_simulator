#include <flutter_linux/flutter_linux.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

#include <limits>

#include "include/hardware_simulator/hardware_simulator_plugin.h"
#include "hardware_simulator_plugin_private.h"
#include "../bridge/linux_session.h"
#include "../input/linux_mouse_state.h"

// This demonstrates a simple unit test of the C portion of this plugin's
// implementation.
//
// Once you have built the plugin's example app, you can run these tests
// from the command line. For instance, for a plugin called my_plugin
// built for x64 debug, run:
// $ build/linux/x64/debug/plugins/my_plugin/my_plugin_test

namespace hardware_simulator {
namespace test {

TEST(HardwareSimulatorPlugin, DetachInvalidatesOnlyTheDepartingSession) {
  for (bool reverse : {false, true}) {
    auto a = std::make_unique<LinuxSession>(nullptr, nullptr);
    auto b = std::make_unique<LinuxSession>(nullptr, nullptr);
    if (reverse) a.swap(b);
    auto departed = a->callbacks();
    auto live = b->callbacks();
    a.reset();
    EXPECT_TRUE(departed.expired());
    EXPECT_FALSE(live.expired());
    g_autoptr(FlMethodResponse) response = b->capture("isLinuxPointerCaptureSupported", nullptr);
    ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
    EXPECT_FALSE(fl_value_get_bool(fl_method_success_response_get_result(
        FL_METHOD_SUCCESS_RESPONSE(response))));
    b.reset();
    EXPECT_TRUE(live.expired());
  }
}

TEST(HardwareSimulatorPlugin, InvalidRequestsDoNotOpenDevices) {
  LinuxSession session(nullptr, nullptr);
  g_autoptr(FlValue) wrong = fl_value_new_bool(false);
  g_autoptr(FlMethodResponse) key = session.input("KeyPress", wrong);
  ASSERT_TRUE(FL_IS_METHOD_ERROR_RESPONSE(key));
  EXPECT_STREQ(fl_method_error_response_get_code(FL_METHOD_ERROR_RESPONSE(key)), "BAD_ARGS");
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "buttonId", fl_value_new_int(6));
  fl_value_set_string_take(args, "isDown", fl_value_new_bool(true));
  g_autoptr(FlMethodResponse) button = session.input("mousePress", args);
  ASSERT_TRUE(FL_IS_METHOD_ERROR_RESPONSE(button));
  EXPECT_STREQ(fl_method_error_response_get_code(FL_METHOD_ERROR_RESPONSE(button)), "UNSUPPORTED");
  fl_value_set_string_take(args, "code", fl_value_new_int(0x100000041LL));
  g_autoptr(FlMethodResponse) overflow = session.input("KeyPress", args);
  ASSERT_TRUE(FL_IS_METHOD_ERROR_RESPONSE(overflow));
  EXPECT_STREQ(fl_method_error_response_get_code(FL_METHOD_ERROR_RESPONSE(overflow)), "BAD_ARGS");
  fl_value_set_string_take(args, "x", fl_value_new_float(std::numeric_limits<double>::infinity()));
  fl_value_set_string_take(args, "y", fl_value_new_float(0));
  fl_value_set_string_take(args, "screenId", fl_value_new_int(0));
  g_autoptr(FlMethodResponse) motion = session.input("mouseMoveR", args);
  ASSERT_TRUE(FL_IS_METHOD_ERROR_RESPONSE(motion));
  EXPECT_STREQ(fl_method_error_response_get_code(FL_METHOD_ERROR_RESPONSE(motion)), "BAD_ARGS");
  EXPECT_EQ(session.input("unknown", nullptr), nullptr);
  EXPECT_EQ(session.capture("unknown", nullptr), nullptr);
  EXPECT_EQ(session.gamepad("unknown", nullptr), nullptr);
}

TEST(HardwareSimulatorPlugin, GetPlatformVersion) {
  g_autoptr(FlMethodResponse) response = get_platform_version();
  ASSERT_NE(response, nullptr);
  ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
  FlValue* result = fl_method_success_response_get_result(
      FL_METHOD_SUCCESS_RESPONSE(response));
  ASSERT_EQ(fl_value_get_type(result), FL_VALUE_TYPE_STRING);
  // The full string varies, so just validate that it has the right format.
  EXPECT_THAT(fl_value_get_string(result), testing::StartsWith("Linux "));
}

TEST(HardwareSimulatorPlugin, ConvertsLogicalScrollToLinuxWheel) {
  EXPECT_EQ(logical_scroll_to_linux_wheel(-80.0, true), 80);
  EXPECT_EQ(logical_scroll_to_linux_wheel(80.0, true), -80);
  EXPECT_EQ(logical_scroll_to_linux_wheel(0.0, true), 0);
  EXPECT_EQ(logical_scroll_to_linux_wheel(-1e100, true), 12000);
  EXPECT_EQ(logical_scroll_to_linux_wheel(80.0, false), 80);
  EXPECT_EQ(logical_scroll_to_linux_wheel(-1e100, false), -12000);
  EXPECT_EQ(
      logical_scroll_to_linux_wheel(
          std::numeric_limits<double>::infinity(), false),
      0);
}

}  // namespace test
}  // namespace hardware_simulator
