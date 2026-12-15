#pragma once

#include "core/json.hpp"

#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

namespace muziko {

std::wstring utf8_to_wide(const std::string& utf8);
std::string wide_to_utf8(const std::wstring& wide);

/// 进程内静态链接 Go 服务层（libmuziko.a，无 HTTP、无外部 DLL）。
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

  bool acquire_handle(std::string& handle_out, std::string& err_out);
  void release_call();

  mutable std::mutex mu_;
  std::condition_variable cv_;
  std::string handle_;
  std::string active_music_dir_;
  bool closing_ = false;
  int in_flight_ = 0;
};

}  // namespace muziko
