cmake_minimum_required(VERSION 3.14)
project(hardware_simulator_input_tests LANGUAGES CXX)
enable_testing()

add_executable(runtime_contract_test runtime_contract_test.cpp)
target_compile_features(runtime_contract_test PRIVATE cxx_std_17)
add_test(NAME runtime_contract COMMAND runtime_contract_test)
add_executable(rumble_callback_registry_test rumble_callback_registry_test.cpp)
target_compile_features(rumble_callback_registry_test PRIVATE cxx_std_17)
add_test(NAME rumble_callback_registry_test COMMAND rumble_callback_registry_test)

if(MSVC)
  target_compile_options(runtime_contract_test PRIVATE /W4 /WX /EHsc /utf-8)
endif()
if(NOT WIN32)
  return()
endif()

add_executable(input_builder_test input_builder_test.cpp ../input/mouse_injector.cpp
  ../input/touch_pen_controller.cpp)
target_compile_features(input_builder_test PRIVATE cxx_std_17)
target_compile_options(input_builder_test PRIVATE /W4 /WX /EHsc /utf-8 /wd4191 /wd4245)
target_link_libraries(input_builder_test PRIVATE user32)
add_test(NAME input_builder COMMAND input_builder_test)

add_executable(window_mouse_test window_mouse_test.cpp ../input/window_mouse.cpp)
target_compile_features(window_mouse_test PRIVATE cxx_std_17)
target_compile_options(window_mouse_test PRIVATE /W4 /WX /utf-8)
target_link_libraries(window_mouse_test PRIVATE user32)
add_test(NAME window_mouse COMMAND window_mouse_test)

add_executable(display_handoff_ready_test display_handoff_ready_test.cpp)
target_compile_features(display_handoff_ready_test PRIVATE cxx_std_17)
target_compile_options(display_handoff_ready_test PRIVATE /W4 /WX /utf-8)
add_test(NAME display_handoff_ready COMMAND display_handoff_ready_test)

add_executable(input_desktop_operation_test input_desktop_operation_test.cpp)
target_compile_features(input_desktop_operation_test PRIVATE cxx_std_17)
target_compile_options(input_desktop_operation_test PRIVATE /W4 /WX /EHsc /utf-8)
target_link_libraries(input_desktop_operation_test PRIVATE user32 advapi32)
add_test(NAME input_desktop_operation COMMAND input_desktop_operation_test)

add_executable(service_command_result_test service_command_result_test.cpp)
target_compile_features(service_command_result_test PRIVATE cxx_std_17)
target_compile_options(service_command_result_test PRIVATE /W4 /WX /utf-8)
add_test(NAME service_command_result COMMAND service_command_result_test)

set(CLOUDPLAYPLUS_SERVICE_SOURCE "${CMAKE_CURRENT_LIST_DIR}/../../../../windows/desktop_service"
  CACHE PATH "Companion service checkout for direct input tests")
if(EXISTS "${CLOUDPLAYPLUS_SERVICE_SOURCE}/src/input_dispatcher.cpp")
  add_executable(direct_input_client_test direct_input_client_test.cpp ../input/window_mouse.cpp
    ../service/desktop_service_input_client.cpp
    "${CLOUDPLAYPLUS_SERVICE_SOURCE}/src/input_dispatcher.cpp")
  target_include_directories(direct_input_client_test PRIVATE "${CLOUDPLAYPLUS_SERVICE_SOURCE}/src")
  target_compile_features(direct_input_client_test PRIVATE cxx_std_17)
  target_compile_definitions(direct_input_client_test PRIVATE UNICODE _UNICODE CLOUDPLAYPLUS_DIRECT_INPUT)
  target_compile_options(direct_input_client_test PRIVATE /W4 /WX /utf-8)
  target_link_libraries(direct_input_client_test PRIVATE user32 advapi32)
  add_test(NAME direct_input_client COMMAND direct_input_client_test)
endif()

add_executable(pointer_coordinates_test pointer_coordinates_test.cpp)
target_compile_features(pointer_coordinates_test PRIVATE cxx_std_17)
target_compile_options(pointer_coordinates_test PRIVATE /W4 /WX /utf-8)
add_test(NAME pointer_coordinates COMMAND pointer_coordinates_test)

add_executable(cursor_position_snapshot_test cursor_position_snapshot_test.cpp)
target_compile_features(cursor_position_snapshot_test PRIVATE cxx_std_17)
target_compile_options(cursor_position_snapshot_test PRIVATE /W4 /WX /utf-8)
target_link_libraries(cursor_position_snapshot_test PRIVATE user32)
add_test(NAME cursor_position_snapshot COMMAND cursor_position_snapshot_test)

add_executable(cursor_visibility_snapshot_test cursor_visibility_snapshot_test.cpp)
target_compile_features(cursor_visibility_snapshot_test PRIVATE cxx_std_17)
target_compile_options(cursor_visibility_snapshot_test PRIVATE /W4 /WX /utf-8)
target_link_libraries(cursor_visibility_snapshot_test PRIVATE user32)
add_test(NAME cursor_visibility_snapshot COMMAND cursor_visibility_snapshot_test)

# 可独立运行，不需要 Flutter，也不会向用户桌面注入输入。
add_executable(desktop_service_input_client_test
  desktop_service_input_client_test.cpp
  ../service/desktop_service_input_client.cpp)
target_compile_features(desktop_service_input_client_test PRIVATE cxx_std_17)
target_compile_definitions(desktop_service_input_client_test PRIVATE UNICODE _UNICODE)
target_compile_options(desktop_service_input_client_test PRIVATE /W4 /WX /utf-8)
target_link_libraries(desktop_service_input_client_test PRIVATE user32)
add_test(NAME desktop_service_input_client COMMAND desktop_service_input_client_test)

add_executable(display_restore_client_test
  display_restore_client_test.cpp ../service/desktop_service_input_client.cpp)
target_compile_features(display_restore_client_test PRIVATE cxx_std_17)
target_compile_definitions(display_restore_client_test PRIVATE UNICODE _UNICODE)
target_compile_options(display_restore_client_test PRIVATE /W4 /WX /utf-8)
target_link_libraries(display_restore_client_test PRIVATE user32)
add_test(NAME display_restore_client COMMAND display_restore_client_test)
set_tests_properties(display_restore_client PROPERTIES TIMEOUT 20)

add_executable(exclusive_display_topology_test
  exclusive_display_topology_test.cpp ../display/virtual_display.cc ../service/desktop_service_input_client.cpp ../display/desktop_icon_layout.cpp)
target_compile_features(exclusive_display_topology_test PRIVATE cxx_std_17)
target_compile_definitions(exclusive_display_topology_test PRIVATE UNICODE _UNICODE)
target_compile_options(exclusive_display_topology_test PRIVATE /W4 /WX /utf-8 /wd4245 /wd4505 /wd4100)
target_link_libraries(exclusive_display_topology_test PRIVATE user32 advapi32 setupapi cfgmgr32 wtsapi32)
add_test(NAME exclusive_display_topology COMMAND exclusive_display_topology_test)
add_executable(desktop_icon_layout_test desktop_icon_layout_test.cpp)
target_compile_features(desktop_icon_layout_test PRIVATE cxx_std_17)
target_compile_options(desktop_icon_layout_test PRIVATE /W4 /WX /utf-8)
add_test(NAME desktop_icon_layout COMMAND desktop_icon_layout_test)
add_executable(parsec_status_test parsec_status_test.cpp)
target_compile_features(parsec_status_test PRIVATE cxx_std_17)
target_compile_options(parsec_status_test PRIVATE /W4 /WX /utf-8 /wd4505 /wd4245)
target_link_libraries(parsec_status_test PRIVATE setupapi cfgmgr32)
add_test(NAME parsec_status COMMAND parsec_status_test)
