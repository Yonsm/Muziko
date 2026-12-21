#include "store/config_store.hpp"
#include "ui/dialogs.hpp"
#include "ui/main_window.hpp"

#include <roapi.h>
#include <shellapi.h>
#include <windows.h>

#include <cwchar>
#include <filesystem>
#include <string>
#include <thread>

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

static int run_apply_update(DWORD old_pid, const std::wstring& target_exe) {
  if (old_pid != 0) {
    if (HANDLE h_old = OpenProcess(SYNCHRONIZE, FALSE, old_pid)) {
      WaitForSingleObject(h_old, 30000);
      CloseHandle(h_old);
    }
  }
  wchar_t self_buf[4096]{};
  DWORD sn = GetModuleFileNameW(nullptr, self_buf, 4096);
  std::wstring self_exe = (sn > 0 && sn < 4096) ? std::wstring(self_buf, sn) : L"";
  bool copied = false;
  if (!self_exe.empty() && !target_exe.empty()) {
    for (int i = 0; i < 30; ++i) {
      if (CopyFileW(self_exe.c_str(), target_exe.c_str(), FALSE)) {
        copied = true;
        break;
      }
      Sleep(200);
    }
  }
  if (!copied && !target_exe.empty()) {
    std::wstring msg = muziko::tr(
        L"无法覆盖当前程序文件（可能被杀毒软件或进程占用）。\n新版本已保留在：\n",
        L"Failed to overwrite the executable (it may be locked by another process or antivirus).\nThe downloaded update has been kept at:\n");
    msg += self_exe.empty() ? target_exe : self_exe;
    msg += muziko::tr(L"\n\n请手动替换或重新下载安装。", L"\n\nPlease replace it manually or reinstall.");
    MessageBoxW(nullptr, msg.c_str(), muziko::tr(L"更新失败", L"Update Failed"), MB_OK | MB_ICONERROR);
  }
  if (!target_exe.empty()) {
    std::wstring cmd = L"\"" + target_exe + L"\"";
    if (copied && !self_exe.empty()) cmd += L" --cleanup-updater \"" + self_exe + L"\"";
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_SHOWNORMAL;
    PROCESS_INFORMATION pi{};
    if (CreateProcessW(target_exe.c_str(), cmd.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
      CloseHandle(pi.hThread);
      CloseHandle(pi.hProcess);
    }
  }
  return 0;
}

int WINAPI wWinMain(HINSTANCE hinst, HINSTANCE, PWSTR, int ncmdshow) {
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

  // 支持 --apply-update / --cleanup-updater、-data / --data <path> 及 muziko:// 协议参数
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  std::wstring custom_data_dir, scheme_url, apply_target, cleanup_updater;
  DWORD apply_old_pid = 0;
  if (argv) {
    for (int i = 1; i < argc; ++i) {
      std::wstring arg(argv[i]);
      if (arg == L"--apply-update" && i + 2 < argc) {
        apply_old_pid = static_cast<DWORD>(std::wcstoul(argv[++i], nullptr, 10));
        apply_target = argv[++i];
      } else if (arg == L"--cleanup-updater" && i + 1 < argc) {
        cleanup_updater = argv[++i];
      } else if ((arg == L"-data" || arg == L"--data") && i + 1 < argc) custom_data_dir = argv[++i];
      else if (arg.rfind(L"-data=", 0) == 0) custom_data_dir = arg.substr(6);
      else if (arg.rfind(L"--data=", 0) == 0) custom_data_dir = arg.substr(7);
      else if (arg.size() > 9 && _wcsnicmp(arg.c_str(), L"muziko://", 9) == 0) scheme_url = arg;
    }
    LocalFree(argv);
  }
  if (!apply_target.empty()) return run_apply_update(apply_old_pid, apply_target);
  if (!cleanup_updater.empty()) {
    wchar_t cur_buf[4096]{};
    DWORD cn = GetModuleFileNameW(nullptr, cur_buf, 4096);
    std::error_code ec;
    std::filesystem::path cur_dir = (cn > 0 && cn < 4096) ? std::filesystem::path(std::wstring(cur_buf, cn)).parent_path() : std::filesystem::path{};
    std::filesystem::path clean_p(cleanup_updater);
    std::wstring fname = clean_p.filename().wstring();
    bool same_dir = !cur_dir.empty() && std::filesystem::equivalent(clean_p.parent_path(), cur_dir, ec);
    if (same_dir && fname.rfind(L".muziko_stage_", 0) == 0) {
      std::thread([p = cleanup_updater]() {
        for (int i = 0; i < 20; ++i) {
          if (DeleteFileW(p.c_str()) || GetLastError() == ERROR_FILE_NOT_FOUND) break;
          Sleep(250);
        }
      }).detach();
    }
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
