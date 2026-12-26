#pragma once

#include <cstdint>
int linux_open_host_input(bool coalesce);
bool linux_host_input_exists(int handle);
extern "C" {
int64_t cpp_host_receive_v1(int64_t id, const char* bytes, int size, int binary);
void cpp_host_disconnect_v1(int64_t id);
int cpp_host_configure_v1(int id, int level, int screen, int raw, int login);
int cpp_host_probe_v1(int id, int64_t ticket, double* values, int count);
void cpp_host_complete_v1(int id, int64_t ticket);
void cpp_host_fallback_v1(int id, int64_t ticket, float x, float y,
                          int button, int pen);
}
