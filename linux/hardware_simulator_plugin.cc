#include "include/hardware_simulator/hardware_simulator_plugin.h"

#include <sys/utsname.h>

#include "hardware_simulator_plugin_private.h"
#include "bridge/linux_method_helpers.h"
#include "bridge/linux_session.h"

using namespace linux_methods;

#define HARDWARE_SIMULATOR_PLUGIN(obj)                                     \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), hardware_simulator_plugin_get_type(), \
                              HardwareSimulatorPlugin))

struct _HardwareSimulatorPlugin {
  GObject parent_instance;
  LinuxSession* session;
};

G_DEFINE_TYPE(HardwareSimulatorPlugin, hardware_simulator_plugin,
              g_object_get_type())

// Called when a method call is received from Flutter.
static void hardware_simulator_plugin_handle_method_call(
    HardwareSimulatorPlugin* self, FlMethodCall* method_call) {
  g_autoptr(FlMethodResponse) response = nullptr;

  const gchar* method = fl_method_call_get_name(method_call);

  auto* args = fl_method_call_get_args(method_call);
  auto& session = *self->session;
  if (session.text(method_call)) return;
  response = session.input(method, args);
  if (!response) response = session.capture(method, args);
  if (!response) response = session.gamepad(method, args);
  if (response) {
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }
  if (strcmp(method, "getPlatformVersion") == 0) {
    response = get_platform_version();
  } else if (strcmp(method, "isRunningAsSystem") == 0) {
    response = success_bool(true);
  } else if (strcmp(method, "setPrimaryDisplay") == 0) {
    response = success_bool(false);
  } else if (strcmp(method, "touchEvent") == 0 ||
             strcmp(method, "touchMove") == 0 ||
             strcmp(method, "penEvent") == 0 ||
             strcmp(method, "penMove") == 0 ||
             strcmp(method, "penHover") == 0 ||
             strcmp(method, "hookCursorImage") == 0 ||
             strcmp(method, "unhookCursorImage") == 0 ||
             strcmp(method, "hookCursorPosition") == 0 ||
             strcmp(method, "unhookCursorPosition") == 0 ||
             strcmp(method, "addDisplayCountChangedCallback") == 0 ||
             strcmp(method, "removeDisplayCountChangedCallback") == 0) {
    response = success_null();
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

FlMethodResponse* get_platform_version() {
  struct utsname uname_data = {};
  uname(&uname_data);
  g_autofree gchar* version = g_strdup_printf("Linux %s", uname_data.version);
  g_autoptr(FlValue) result = fl_value_new_string(version);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

static void hardware_simulator_plugin_dispose(GObject* object) {
  auto* self = HARDWARE_SIMULATOR_PLUGIN(object);
  delete self->session;
  self->session = nullptr;
  G_OBJECT_CLASS(hardware_simulator_plugin_parent_class)->dispose(object);
}

static void hardware_simulator_plugin_class_init(
    HardwareSimulatorPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = hardware_simulator_plugin_dispose;
}

static void hardware_simulator_plugin_init(HardwareSimulatorPlugin* self) {
  self->session = nullptr;
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* method_call,
                           gpointer user_data) {
  HardwareSimulatorPlugin* plugin = HARDWARE_SIMULATOR_PLUGIN(user_data);
  hardware_simulator_plugin_handle_method_call(plugin, method_call);
}

void hardware_simulator_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  HardwareSimulatorPlugin* plugin = HARDWARE_SIMULATOR_PLUGIN(
      g_object_new(hardware_simulator_plugin_get_type(), nullptr));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel =
      fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                            "hardware_simulator", FL_METHOD_CODEC(codec));
  plugin->session =
      new LinuxSession(channel, fl_plugin_registrar_get_view(registrar));
  fl_method_channel_set_method_call_handler(
      channel, method_call_cb, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}
