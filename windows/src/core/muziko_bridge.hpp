#pragma once

#include "core/json.hpp"

#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

namespace muziko {

std::wstring utf8_to_wide(const std::string& utf8);
std::string wide_to_utf8(const std::wstring& wide);

/// 进程内动态加载 muziko.dll，直接调用 Go 服务层（无 HTTP）。
class MuzikoBridge {
 public:
  static MuzikoBridge& instance();

  bool open(const std::string& music_dir, std::string& err_out);
  void close();

  bool is_open() const;
  std::string current_music_dir() const;

  bool invoke(const std::string& op, const json::Object& args,
              json::Value& result_out, std::string& err_out);
  bool read_library_pic(const std::string& file, std::vector<uint8_t>& bytes_out, std::string& err_out);

 private:
  MuzikoBridge() = default;
  ~MuzikoBridge();
  MuzikoBridge(const MuzikoBridge&) = delete;
  MuzikoBridge& operator=(const MuzikoBridge&) = delete;

  bool ensure_loaded(std::string& err_out);

  using FnOpenService = char* (*)(const char*);
  using FnCloseService = void (*)(const char*);
  using FnInvoke = char* (*)(const char*, const char*, const char*);
  using FnReadLibraryPic = char* (*)(const char*, const char*, int*);
  using FnFreeString = void (*)(char*);

  struct Session {
    std::string handle;
    FnInvoke invoke = nullptr;
    FnReadLibraryPic read_pic = nullptr;
    FnFreeString free_fn = nullptr;
  };
  bool snapshot_session(Session& out, std::string& err_out) const;

  mutable std::mutex mu_;
  void* module_ = nullptr;
  FnOpenService fn_open_ = nullptr;
  FnCloseService fn_close_ = nullptr;
  FnInvoke fn_invoke_ = nullptr;
  FnReadLibraryPic fn_read_pic_ = nullptr;
  FnFreeString fn_free_ = nullptr;
  std::string handle_;
  std::string active_music_dir_;
};

}  // namespace muziko
