#include "linux_method_helpers.h"
#include "linux_session.h"

using namespace linux_methods;

FlMethodResponse* LinuxSession::gamepad(const char* method, FlValue* args) {
  FlMethodResponse* response = nullptr;
  if (strcmp(method, "createGameController") == 0) {
    response = success_int(gamepads.create());
  } else if (strcmp(method, "removeGameController") == 0 ||
             strcmp(method, "doControlAction") == 0) {
    FlValue* id_value =
        args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
            ? fl_value_lookup_string(args, "id")
            : nullptr;
    const int64_t id =
        id_value != nullptr && fl_value_get_type(id_value) == FL_VALUE_TYPE_INT
            ? fl_value_get_int(id_value)
            : -1;
    if (id < 1 || id > 4) {
      response = bad_args("Invalid virtual gamepad id.");
    } else if (strcmp(method, "removeGameController") == 0) {
      response = success_int(gamepads.remove(id) ? 1 : 0);
    } else {
      FlValue* action = fl_value_lookup_string(args, "action");
      if (action == nullptr ||
          fl_value_get_type(action) != FL_VALUE_TYPE_STRING ||
          !gamepads.apply(id, fl_value_get_string(action))) {
        response = bad_args(
            "Invalid virtual gamepad state or controller unavailable.");
      } else {
        response = success_null();
      }
    }
  }
  return response;
}
