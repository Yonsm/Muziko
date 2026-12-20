#include "store/config_store.hpp"
#include "ui/dialogs.hpp"
#include "ui/main_window.hpp"

#include <roapi.h>
#include <shellapi.h>
#include <windows.h>

#include <string>

static void register_muziko_url_scheme() {
  wchar_t exe[MAX_PATH]{}, cur[1024]{};
  if (DWORD n = GetModuleFileNameW(nullptr, exe, MAX_PATH); n == 0 || n >= MAX_PATH) return;
  std::wstring cmd = L"\"" + std::wstring(exe) + L"\" \"%1\"";
  DWORD sz = sizeof(cur);
  if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Classes\\muziko\\shell\\open\\command", nullptr, RRF_RT_REG_SZ, nullptr, cur, &sz) == ERROR_SUCCESS && cmd == cur) return;
  auto set = [](const wchar_t* sub, const wchar_t* name, const std::wstring& v) {
    RegSetKeyValueW(HKEY_CURRENT_USER, sub, name, REG_SZ, v.c_str(), static_cast<DWORD>((v.size() + 1) * sizeof(wchar_t)));
  };
  set(L"Software\\Classes\\muziko", nullptr, L"URL:Muziko Protocol");
  set(L"Software\\Classes\\muziko", L"URL Protocol", L"");
  set(L"Software\\Classes\\muziko\\shell\\open\\command", nullptr, cmd);
}

int WINAPI wWinMain(HINSTANCE hinst, HINSTANCE, PWSTR, int ncmdshow) {
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

  // 支持 -data / --data <path> 隔离配置与个人数据（用于便携模式或临时测试）及 muziko:// 协议参数
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  std::wstring custom_data_dir, scheme_url;
  if (argv) {
    for (int i = 1; i < argc; ++i) {
      std::wstring arg(argv[i]);
      if ((arg == L"-data" || arg == L"--data") && i + 1 < argc) custom_data_dir = argv[++i];
      else if (arg.rfind(L"-data=", 0) == 0) custom_data_dir = arg.substr(6);
      else if (arg.rfind(L"--data=", 0) == 0) custom_data_dir = arg.substr(7);
      else if (arg.size() > 9 && _wcsnicmp(arg.c_str(), L"muziko://", 9) == 0) scheme_url = arg;
    }
    LocalFree(argv);
  }
  if (!custom_data_dir.empty()) muziko::ConfigStore::set_data_dir_override(custom_data_dir);
  else register_muziko_url_scheme();

  // 若指定了独立数据目录，使用隔离互斥体，避免与现有实例冲突
  std::wstring mutex_name = L"Local\\MuzikoWindowsSingleInstance";
  if (!custom_data_dir.empty()) mutex_name += L"_" + std::to_wstring(std::hash<std::wstring>{}(custom_data_dir));

  HANDLE mutex = CreateMutexW(nullptr, TRUE, mutex_name.c_str());
  if (mutex && GetLastError() == ERROR_ALREADY_EXISTS) {
    if (HWND existing = FindWindowW(L"MuzikoMainWindowClass", nullptr)) {
      if (!scheme_url.empty()) {
        COPYDATASTRUCT cds{muziko::kCopyDataSchemeUrl, static_cast<DWORD>((scheme_url.size() + 1) * sizeof(wchar_t)), scheme_url.data()};
        SendMessageW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&cds));
      }
      DWORD pid = 0;
      if (GetWindowThreadProcessId(existing, &pid) && pid != 0) AllowSetForegroundWindow(pid);
      PostMessageW(existing, muziko::WM_APP_ACTIVATE_EXISTING, 0, 0);
    }
    CloseHandle(mutex);
    return 0;
  }

  HRESULT hr_com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  if (FAILED(hr_com) && hr_com != RPC_E_CHANGED_MODE) {
    if (mutex) CloseHandle(mutex);
    return 1;
  }
  HRESULT hr_ro = RoInitialize(RO_INIT_SINGLETHREADED);

  int code = 0;
  {
    muziko::MainWindow win;
    if (win.create(hinst, ncmdshow)) {
      if (!scheme_url.empty()) win.handle_scheme_url(scheme_url);
      code = win.run_loop();
    }
  }

  muziko::dialogs::shutdown_d2d();
  if (SUCCEEDED(hr_ro)) RoUninitialize();
  if (SUCCEEDED(hr_com)) CoUninitialize();
  if (mutex) CloseHandle(mutex);
  return code;
}
