#include "../display/parsec-vdd.h"
#include <stdexcept>
#include <cstring>
#define CHECK(x) do { if (!(x)) throw std::runtime_error(#x); } while (0)
int main() {
    using namespace parsec_vdd;
    CHECK(ClassifyDeviceStatus(DN_DRIVER_LOADED | DN_HAS_PROBLEM, CM_PROB_FAILED_POST_START) == DEVICE_DRIVER_ERROR);
    CHECK(ClassifyDeviceStatus(DN_STARTED | DN_HAS_PROBLEM, CM_PROB_DISABLED) == DEVICE_DISABLED);
    CHECK(ClassifyDeviceStatus(DN_STARTED | DN_DRIVER_LOADED, 0) == DEVICE_OK);
    CHECK(ClassifyDeviceStatus(DN_HAS_PROBLEM, CM_PROB_NEED_RESTART) == DEVICE_RESTART_REQUIRED);
    CHECK(std::strcmp(InitializationFailure(DEVICE_NOT_INSTALLED), "virtual_display_driver_missing") == 0);
    CHECK(std::strcmp(InitializationFailure(DEVICE_DISABLED), "virtual_display_driver_disabled") == 0);
    CHECK(std::strcmp(InitializationFailure(DEVICE_DISABLED_SERVICE), "virtual_display_driver_disabled") == 0);
    CHECK(std::strcmp(InitializationFailure(DEVICE_DRIVER_ERROR), "virtual_display_driver_error") == 0);
    CHECK(std::strcmp(InitializationFailure(DEVICE_UNKNOWN_PROBLEM), "virtual_display_unavailable") == 0);
    CHECK(std::strcmp(InitializationFailure(DEVICE_INACCESSIBLE), "virtual_display_unavailable") == 0);
    CHECK(InitializationFailure(DEVICE_OK) == nullptr);
    CHECK(InitializationFailure(DEVICE_RESTART_REQUIRED) == nullptr);
    return 0;
}
