#include "core/muziko_bridge.hpp"
#include "core/models.hpp"
#include "store/config_store.hpp"

#if defined(__clang__) || defined(__GNUC__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wpedantic"
#endif
#include "muziko.h"
#if defined(__clang__) || defined(__GNUC__)
#pragma GCC diagnostic pop
#endif

#include <windows.h>

#include <chrono>

namespace muziko {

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
  // 故意不析构，避免进程退出时仍未结束的分离线程访问已销毁的 mutex/handle。
  static MuzikoBridge* inst = new MuzikoBridge();
  return *inst;
}

MuzikoBridge::~MuzikoBridge() {
  close();
}

bool MuzikoBridge::open(const std::string& music_dir, std::string& err_out) {
  std::lock_guard<std::mutex> lock(mu_);

  if (!handle_.empty() && active_music_dir_ == music_dir) {
    return true;
  }
  if (!handle_.empty()) {
    MuzikoCloseService(const_cast<char*>(handle_.c_str()));
    handle_.clear();
    active_music_dir_.clear();
  }

  json::Object open_args;
  open_args["musicDir"] = music_dir;
  open_args["dataDir"] = wide_to_utf8(ConfigStore::app_data_dir());
  std::string payload = json::dump(json::Value(std::move(open_args)));
  char* raw = MuzikoOpenService(const_cast<char*>(payload.c_str()));
  if (!raw) {
    err_out = tr_u8("内置核心初始化失败（MuzikoOpenService 返回空指针）", "Built-in core init failed (MuzikoOpenService returned null)");
    return false;
  }
  std::string out(raw);
  MuzikoFreeString(raw);

  if (out.rfind("ERR:", 0) == 0) {
    err_out = out.substr(4);
    return false;
  }
  handle_ = std::move(out);
  active_music_dir_ = music_dir;
  closing_ = false;
  return true;
}

void MuzikoBridge::close() {
  std::string closing_handle;
  {
    std::unique_lock<std::mutex> lock(mu_);
    closing_ = true;
    closing_handle = std::move(handle_);
    handle_.clear();
    active_music_dir_.clear();
    cv_.wait_for(lock, std::chrono::milliseconds(500), [this]() { return in_flight_ == 0; });
  }
  if (!closing_handle.empty()) {
    MuzikoCloseService(const_cast<char*>(closing_handle.c_str()));
  }
}

bool MuzikoBridge::is_open() const {
  std::lock_guard<std::mutex> lock(mu_);
  return !closing_ && !handle_.empty();
}

std::string MuzikoBridge::current_music_dir() const {
  std::lock_guard<std::mutex> lock(mu_);
  return active_music_dir_;
}

bool MuzikoBridge::acquire_handle(std::string& handle_out, std::string& err_out) {
  std::lock_guard<std::mutex> lock(mu_);
  if (closing_ || handle_.empty()) {
    err_out = tr_u8("内置核心尚未启动", "Built-in core is not started");
    return false;
  }
  handle_out = handle_;
  ++in_flight_;
  return true;
}

void MuzikoBridge::release_call() {
  std::lock_guard<std::mutex> lock(mu_);
  if (--in_flight_ == 0 && closing_) {
    cv_.notify_all();
  }
}

bool MuzikoBridge::invoke(const std::string& op, const json::Object& args,
                          json::Value& result_out, std::string& err_out) {
  std::string handle;
  if (!acquire_handle(handle, err_out)) return false;
  struct CallGuard {
    MuzikoBridge* self;
    ~CallGuard() { self->release_call(); }
  } guard{this};

  std::string payload = args.empty() ? "{}" : json::dump(json::Value(args));
  char* raw = MuzikoInvoke(const_cast<char*>(handle.c_str()),
                           const_cast<char*>(op.c_str()),
                           const_cast<char*>(payload.c_str()));
  if (!raw) {
    err_out = tr_u8("内置核心无响应", "Built-in core did not respond");
    return false;
  }
  std::string text(raw);
  MuzikoFreeString(raw);

  if (!json::parse(text, result_out) || !result_out.is_object()) {
    err_out = tr_u8("内置核心返回了无效 JSON", "Built-in core returned invalid JSON");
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
  std::string handle;
  if (!acquire_handle(handle, err_out)) return false;
  struct CallGuard {
    MuzikoBridge* self;
    ~CallGuard() { self->release_call(); }
  } guard{this};
  int len = 0;
  char* raw = MuzikoReadLibraryPic(const_cast<char*>(handle.c_str()),
                                   const_cast<char*>(file.c_str()), &len);
  if (!raw || len <= 0) {
    if (raw) MuzikoFreeString(raw);
    err_out = tr_u8("无内嵌封面", "No embedded cover");
    return false;
  }
  bytes_out.assign(reinterpret_cast<const uint8_t*>(raw),
                   reinterpret_cast<const uint8_t*>(raw) + len);
  MuzikoFreeString(raw);
  return true;
}

}  // namespace muziko
