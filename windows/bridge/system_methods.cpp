#include "../hardware_simulator_plugin.h"
#include "notification_window.h"
#include "../service/desktop_service_input_client.h"
#include "../service/service_command_result.h"
#include <VersionHelpers.h>
#include <sddl.h>
#include <shellapi.h>
#include <shlwapi.h>
#include <sstream>
#include <iostream>
#pragma comment(lib, "shlwapi.lib")

namespace hardware_simulator {

BOOL IsRunningAsSystem() {
    BOOL bIsSystem = FALSE;
    HANDLE hToken = NULL;
    DWORD dwLengthNeeded = 0;
    PTOKEN_USER pTokenUser = NULL;

    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &hToken)) {
        return FALSE;
    }

    if (!GetTokenInformation(hToken, TokenUser, NULL, 0, &dwLengthNeeded) &&
        (GetLastError() != ERROR_INSUFFICIENT_BUFFER)) {
        CloseHandle(hToken);
        return FALSE;
    }

    pTokenUser = (PTOKEN_USER)LocalAlloc(LPTR, dwLengthNeeded);
    if (!pTokenUser) {
        CloseHandle(hToken);
        return FALSE;
    }

    if (!GetTokenInformation(hToken, TokenUser, pTokenUser, dwLengthNeeded, &dwLengthNeeded)) {
        LocalFree(pTokenUser);
        CloseHandle(hToken);
        return FALSE;
    }

    PSID pSystemSid = NULL;
    SID_IDENTIFIER_AUTHORITY NtAuthority = SECURITY_NT_AUTHORITY;
    if (!AllocateAndInitializeSid(&NtAuthority, 1, SECURITY_LOCAL_SYSTEM_RID,
        0, 0, 0, 0, 0, 0, 0, &pSystemSid)) {
        LocalFree(pTokenUser);
        CloseHandle(hToken);
        return FALSE;
    }

    if (EqualSid(pTokenUser->User.Sid, pSystemSid)) {
        bIsSystem = TRUE;
    }

    FreeSid(pSystemSid);
    LocalFree(pTokenUser);
    CloseHandle(hToken);

    return bIsSystem;
}

bool RunExeAsAdmin(
    LPCWSTR lpExeFileName,
    LPCWSTR lpArguments,
    DWORD* pErrorCode = nullptr,
    bool bWait = false
) {
    WCHAR exePath[MAX_PATH] = {0};
    if (0 == GetModuleFileNameW(nullptr, exePath, MAX_PATH)) {
        if (pErrorCode) *pErrorCode = GetLastError();
        return false;
    }

    WCHAR exeDir[MAX_PATH] = {0};
    wcscpy_s(exeDir, exePath);
    if (!PathRemoveFileSpecW(exeDir)) {
        if (pErrorCode) *pErrorCode = ERROR_PATH_NOT_FOUND;
        return false;
    }

    WCHAR targetPath[MAX_PATH] = {0};
    if (!PathCombineW(targetPath, exeDir, lpExeFileName)) {
        if (pErrorCode) *pErrorCode = ERROR_INVALID_NAME;
        return false;
    }

    if (INVALID_FILE_ATTRIBUTES == GetFileAttributesW(targetPath)) {
        if (pErrorCode) *pErrorCode = GetLastError();
        return false;
    }

    SHELLEXECUTEINFOW sei = { sizeof(sei) };
    sei.lpVerb = L"runas";
    sei.lpFile = targetPath;
    sei.lpParameters = lpArguments;
    sei.nShow = SW_HIDE;

    if (bWait) {
        sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    }

    if (!ShellExecuteExW(&sei)) {
        const DWORD err = GetLastError();
        if (pErrorCode) *pErrorCode = err;
        return false;
    }

    if (bWait) return WaitForServiceCommand(sei.hProcess, pErrorCode);
    if (pErrorCode) *pErrorCode = ERROR_SUCCESS;
    return true;
}

// https://sunlogin.oray.com/news/16158.html
void setDragWindowContents(bool enable) {
  HKEY hKey;
  if (RegOpenKeyEx(HKEY_CURRENT_USER, TEXT("Control Panel\\Desktop"), 0,
                   KEY_SET_VALUE, &hKey) == ERROR_SUCCESS) {
    DWORD value = enable ? 1 : 0;
    RegSetValueEx(hKey, TEXT("DragFullWindows"), 0, REG_DWORD,
                  (const BYTE *)&value, sizeof(value));
    RegCloseKey(hKey);
    SystemParametersInfo(SPI_SETDRAGFULLWINDOWS, value, nullptr,
                         SPIF_UPDATEINIFILE | SPIF_SENDCHANGE);

  } else {
    std::cerr << "Failed to open registry key." << std::endl;
  }
}

std::wstring stringToWstring(const std::string& str) {
    int wideCharLen = MultiByteToWideChar(CP_UTF8, 0, str.c_str(), -1, nullptr, 0);
    if (wideCharLen <= 0) return L"";

    std::wstring wstr(wideCharLen, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, str.c_str(), -1, &wstr[0], wideCharLen);
    wstr.pop_back();
    return wstr;
}

bool HardwareSimulatorPlugin::HandleSystem(const Call& method_call, Reply& result) {
  const auto* args = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (method_call.method_name().compare("getPlatformVersion") == 0) {
    std::ostringstream version_stream;
    version_stream << "Windows ";
    if (IsWindows10OrGreater()) {
      version_stream << "10+";
    } else if (IsWindows8OrGreater()) {
      version_stream << "8";
    } else if (IsWindows7OrGreater()) {
      version_stream << "7";
    }
    result->Success(flutter::EncodableValue(version_stream.str()));
  } else if (method_call.method_name().compare("setDesktopServiceAvailable") == 0) {
    bool available = false;
    if (args) {
      auto available_iter = args->find(flutter::EncodableValue("available"));
      if (available_iter != args->end() &&
          std::holds_alternative<bool>(available_iter->second)) {
        available = std::get<bool>(available_iter->second);
      }
    }
    DesktopServiceInputClient::Instance().SetServiceAvailable(available);
    result->Success();
  } else if (method_call.method_name().compare("getMonitorCount") == 0) {
    int monitorCount = GetSystemMetrics(SM_CMONITORS);
    //update_monitors();
    result->Success(flutter::EncodableValue(monitorCount));
  } else if (method_call.method_name().compare("registerService") == 0) {
        DWORD error = ERROR_SUCCESS;
        if (RunExeAsAdmin(L"cloudplayplus_desktop_svc.exe", L"--install", &error, true)) {
            result->Success(flutter::EncodableValue(true));
        } else if (error == ERROR_CANCELLED) {
            result->Success(flutter::EncodableValue(false));
        } else {
            result->Error("service_install_failed", "安装系统服务失败",
                          flutter::EncodableValue(static_cast<int64_t>(error)));
        }
  } else if (method_call.method_name().compare("unregisterService") == 0) {
        DWORD error = ERROR_SUCCESS;
        if (RunExeAsAdmin(L"cloudplayplus_desktop_svc.exe", L"--uninstall", &error, true)) {
            result->Success(flutter::EncodableValue());
        } else {
            result->Error("service_uninstall_failed", "卸载系统服务失败",
                          flutter::EncodableValue(static_cast<int64_t>(error)));
        }
  } else if (method_call.method_name().compare("isRunningAsSystem") == 0) {
        if (IsRunningAsSystem()) {
            result->Success(flutter::EncodableValue(true));
        }
        else {
            result->Success(flutter::EncodableValue(false));
        }
  } else if (method_call.method_name().compare("showNotification") == 0) {
        auto content = static_cast<std::string>(std::get<std::string>((args->find(flutter::EncodableValue("content")))->second));
        NotificationWindow::Show(stringToWstring(content));
        result->Success();
  } else if (method_call.method_name().compare("putImmersiveModeEnabled") == 0) {
     auto enabled = (args->find(flutter::EncodableValue("enabled")))->second;
     bool immersive_enabled = static_cast<bool>(std::get<bool>((enabled)));
     SetImmersiveMode(immersive_enabled);
     result->Success(flutter::EncodableValue(true));
  } else if (method_call.method_name().compare("setDragWindowContents") == 0) {
     auto enabled = (args->find(flutter::EncodableValue("enabled")))->second;
     bool immersive_enabled = static_cast<bool>(std::get<bool>((enabled)));
     setDragWindowContents(immersive_enabled);
     result->Success();
  } else if (method_call.method_name().compare("lockCursor") == 0) {
        LockCursor();
        result->Success(flutter::EncodableValue(true));
  } else if (method_call.method_name().compare("unlockCursor") == 0) {
        UnlockCursor();
        result->Success(flutter::EncodableValue(true));
  } else if (method_call.method_name().compare("unlockCursorAndReseed") == 0) {
        auto percentx = (args->find(flutter::EncodableValue("x")))->second;
        auto percenty = (args->find(flutter::EncodableValue("y")))->second;
        UnlockCursorAndReseed(
            static_cast<double>(std::get<double>(percentx)),
            static_cast<double>(std::get<double>(percenty)));
        result->Success(flutter::EncodableValue(true));
  } else if (method_call.method_name().compare("updateStaticMonitors") == 0) {
        UpdateStaticMonitors();
        result->Success();
  } else {
    return false;
  }
  return true;
}

}  // namespace hardware_simulator
