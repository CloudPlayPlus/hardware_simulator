#pragma once

#include <flutter_linux/flutter_linux.h>

#include <climits>
#include <cstring>

namespace linux_methods {

inline FlMethodResponse* success_null() {
  return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
}

inline FlMethodResponse* success_bool(bool value) {
  g_autoptr(FlValue) result = fl_value_new_bool(value);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

inline FlMethodResponse* success_int(int value) {
  g_autoptr(FlValue) result = fl_value_new_int(value);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

inline FlMethodResponse* bad_args(const char* message) {
  return FL_METHOD_RESPONSE(
      fl_method_error_response_new("BAD_ARGS", message, nullptr));
}

inline FlMethodResponse* unsupported(const char* message) {
  return FL_METHOD_RESPONSE(
      fl_method_error_response_new("UNSUPPORTED", message, nullptr));
}

inline double get_double_arg(FlValue* args, const char* key, bool* ok) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    *ok = false;
    return 0.0;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr) {
    *ok = false;
    return 0.0;
  }
  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT) {
    return fl_value_get_float(value);
  }
  if (fl_value_get_type(value) == FL_VALUE_TYPE_INT) {
    return static_cast<double>(fl_value_get_int(value));
  }
  *ok = false;
  return 0.0;
}

inline int get_int_arg(FlValue* args, const char* key, bool* ok) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    *ok = false;
    return 0;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_INT) {
    *ok = false;
    return 0;
  }
  const auto number = fl_value_get_int(value);
  if (number < INT_MIN || number > INT_MAX) {
    *ok = false;
    return 0;
  }
  return static_cast<int>(number);
}

inline bool get_bool_arg(FlValue* args, const char* key, bool* ok) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    *ok = false;
    return false;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
    *ok = false;
    return false;
  }
  return fl_value_get_bool(value);
}

}  // namespace linux_methods
