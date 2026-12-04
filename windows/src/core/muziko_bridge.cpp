#include "core/muziko_bridge.hpp"
#include "store/config_store.hpp"

#include <windows.h>

#include <filesystem>
#include <fstream>
#include <sstream>
#include <vector>

namespace muziko {

namespace {

std::string format_win32_error(DWORD code) {
  wchar_t* msg_buf = nullptr;
  DWORD len = FormatMessageW(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr, code, MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
      reinterpret_cast<LPWSTR>(&msg_buf), 0, nullptr);
  std::string out;
  if (len > 0 && msg_buf) {
    std::wstring w(msg_buf, len);
    while (!w.empty() && (w.back() == L'\r' || w.back() == L'\n' || w.back() == L' ')) {
      w.pop_back();
    }
    out = wide_to_utf8(w);
    LocalFree(msg_buf);
  }
  return out;
}

}  // namespace

std::wstring utf8_to_wide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), len);
  return out;
}

std::string wide_to_utf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                                nullptr, 0, nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), len, nullptr, nullptr);
  return out;
}

MuzikoBridge& MuzikoBridge::instance() {
  static MuzikoBridge inst;
  return inst;
}

MuzikoBridge::~MuzikoBridge() {
  close();
}

bool MuzikoBridge::ensure_loaded(std::string& err_out) {
  if (module_) return true;

  wchar_t exe_path[MAX_PATH] = {};
  GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  std::filesystem::path exe_dir = std::filesystem::path(exe_path).parent_path();
  std::filesystem::path dll_path = exe_dir / L"muziko.dll";

  std::error_code ec;
  bool exists_beside_exe = std::filesystem::exists(dll_path, ec);
  if (!exists_beside_exe) {
    err_out = "未找到核心动态库 muziko.dll。请确认 muziko.dll 与 muziko-desktop.exe 位于同一目录：" +
              wide_to_utf8(exe_dir.wstring());
    return false;
  }

  HMODULE mod = LoadLibraryExW(dll_path.c_str(), nullptr,
                               LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
  if (!mod) {
    DWORD code = GetLastError();
    std::string detail = format_win32_error(code);
    err_out = "加载 muziko.dll 失败（错误 " + std::to_string(code) +
              (detail.empty() ? "" : ("：" + detail)) + "）。";
    return false;
  }

  fn_open_ = reinterpret_cast<FnOpenService>(GetProcAddress(mod, "MuzikoOpenService"));
  fn_close_ = reinterpret_cast<FnCloseService>(GetProcAddress(mod, "MuzikoCloseService"));
  fn_invoke_ = reinterpret_cast<FnInvoke>(GetProcAddress(mod, "MuzikoInvoke"));
  fn_read_pic_ = reinterpret_cast<FnReadLibraryPic>(GetProcAddress(mod, "MuzikoReadLibraryPic"));
  fn_free_ = reinterpret_cast<FnFreeString>(GetProcAddress(mod, "MuzikoFreeString"));

  std::vector<const char*> missing;
  if (!fn_open_) missing.push_back("MuzikoOpenService");
  if (!fn_close_) missing.push_back("MuzikoCloseService");
  if (!fn_invoke_) missing.push_back("MuzikoInvoke");
  if (!fn_read_pic_) missing.push_back("MuzikoReadLibraryPic");
  if (!fn_free_) missing.push_back("MuzikoFreeString");
  if (!missing.empty()) {
    FreeLibrary(mod);
    fn_open_ = nullptr;
    fn_close_ = nullptr;
    fn_invoke_ = nullptr;
    fn_read_pic_ = nullptr;
    fn_free_ = nullptr;
    std::ostringstream oss;
    oss << "muziko.dll 导出符号不完整，缺少：";
    for (size_t i = 0; i < missing.size(); ++i) {
      if (i > 0) oss << ", ";
      oss << missing[i];
    }
    err_out = oss.str();
    return false;
  }

  module_ = mod;
  return true;
}

bool MuzikoBridge::open(const std::string& music_dir, std::string& err_out) {
  std::lock_guard<std::mutex> lock(mu_);
  if (!ensure_loaded(err_out)) return false;

  if (!handle_.empty() && active_music_dir_ == music_dir) {
    return true;
  }
  if (!handle_.empty()) {
    fn_close_(handle_.c_str());
    handle_.clear();
  }

  json::Object open_args;
  open_args["musicDir"] = music_dir;
  open_args["dataDir"] = wide_to_utf8(ConfigStore::app_data_dir());
  std::string payload = json::dump(json::Value(std::move(open_args)));
  char* raw = fn_open_(payload.c_str());
  if (!raw) {
    err_out = "内置核心初始化失败（MuzikoOpenService 返回空指针）";
    return false;
  }
  std::string out(raw);
  fn_free_(raw);

  if (out.rfind("ERR:", 0) == 0) {
    err_out = out.substr(4);
    return false;
  }
  handle_ = std::move(out);
  active_music_dir_ = music_dir;
  return true;
}

void MuzikoBridge::close() {
  std::lock_guard<std::mutex> lock(mu_);
  if (!handle_.empty() && fn_close_) {
    fn_close_(handle_.c_str());
    handle_.clear();
  }
}

bool MuzikoBridge::is_open() const {
  std::lock_guard<std::mutex> lock(mu_);
  return !handle_.empty();
}

std::string MuzikoBridge::current_music_dir() const {
  std::lock_guard<std::mutex> lock(mu_);
  return active_music_dir_;
}

bool MuzikoBridge::snapshot_session(Session& out, std::string& err_out) const {
  std::lock_guard<std::mutex> lock(mu_);
  if (handle_.empty() || !fn_invoke_ || !fn_read_pic_ || !fn_free_) {
    err_out = "内置核心尚未启动";
    return false;
  }
  out.handle = handle_;
  out.invoke = fn_invoke_;
  out.read_pic = fn_read_pic_;
  out.free_fn = fn_free_;
  return true;
}

bool MuzikoBridge::invoke(const std::string& op, const json::Object& args,
                          json::Value& result_out, std::string& err_out) {
  Session s;
  if (!snapshot_session(s, err_out)) return false;

  std::string payload = args.empty() ? "{}" : json::dump(json::Value(args));
  char* raw = s.invoke(s.handle.c_str(), op.c_str(), payload.c_str());
  if (!raw) {
    err_out = "内置核心无响应";
    return false;
  }
  std::string text(raw);
  s.free_fn(raw);

  if (!json::parse(text, result_out) || !result_out.is_object()) {
    err_out = "内置核心返回了无效 JSON";
    return false;
  }
  std::string err = result_out.str("error");
  if (!err.empty()) {
    err_out = std::move(err);
    return false;
  }
  return true;
}

bool MuzikoBridge::read_library_pic(const std::string& file,
                                    std::vector<uint8_t>& bytes_out,
                                    std::string& err_out) {
  Session s;
  if (!snapshot_session(s, err_out)) return false;
  int len = 0;
  char* raw = s.read_pic(s.handle.c_str(), file.c_str(), &len);
  if (!raw || len <= 0) {
    if (raw) s.free_fn(raw);
    err_out = "无内嵌封面";
    return false;
  }
  bytes_out.assign(reinterpret_cast<const uint8_t*>(raw),
                   reinterpret_cast<const uint8_t*>(raw) + len);
  s.free_fn(raw);
  return true;
}

}  // namespace muziko
