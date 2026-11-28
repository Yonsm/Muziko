#include "store/config_store.hpp"
#include "ui/main_window.hpp"

#include <roapi.h>
#include <shellapi.h>
#include <windows.h>

#include <string>

int WINAPI wWinMain(HINSTANCE hinst, HINSTANCE, PWSTR, int ncmdshow) {
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

  // 支持 -data / --data <path> 隔离配置与个人数据（用于便携模式或临时测试）
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  std::wstring custom_data_dir;
  if (argv) {
    for (int i = 1; i < argc; ++i) {
      std::wstring arg(argv[i]);
      if ((arg == L"-data" || arg == L"--data") && i + 1 < argc) {
        custom_data_dir = argv[++i];
      } else if (arg.rfind(L"-data=", 0) == 0) {
        custom_data_dir = arg.substr(6);
      } else if (arg.rfind(L"--data=", 0) == 0) {
        custom_data_dir = arg.substr(7);
      }
    }
    LocalFree(argv);
  }
  if (!custom_data_dir.empty()) {
    muziko::ConfigStore::set_data_dir_override(custom_data_dir);
  }

  // 若指定了独立数据目录，使用隔离互斥体，避免与现有实例冲突
  std::wstring mutex_name = L"Local\\MuzikoWindowsSingleInstance";
  if (!custom_data_dir.empty()) {
    size_t h = std::hash<std::wstring>{}(custom_data_dir);
    mutex_name += L"_" + std::to_wstring(h);
  }

  HANDLE mutex = CreateMutexW(nullptr, TRUE, mutex_name.c_str());
  if (mutex && GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = FindWindowW(L"MuzikoMainWindowClass", nullptr);
    if (existing) {
      PostMessageW(existing, muziko::WM_APP_ACTIVATE_EXISTING, 0, 0);
    }
    CloseHandle(mutex);
    return 0;
  }

  CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  RoInitialize(RO_INIT_SINGLETHREADED);

  int code = 0;
  {
    muziko::MainWindow win;
    if (win.create(hinst, ncmdshow)) {
      code = win.run_loop();
    }
  }

  RoUninitialize();
  CoUninitialize();
  if (mutex) CloseHandle(mutex);
  return code;
}
