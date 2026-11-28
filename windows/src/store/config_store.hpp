#pragma once

#include <string>

namespace muziko {

/// 仅设备本地设置；跨端共享的用户数据与播放偏好统一由 UserStore 写入 muziko.json。
struct AppConfig {
  std::string music_dir;
  bool minimize_to_tray = true;
  int window_w = 1120;
  int window_h = 740;
};

class ConfigStore {
 public:
  /// 覆盖数据目录（用于临时测试或便携模式，不触碰 %APPDATA%\Muziko）。
  static void set_data_dir_override(const std::wstring& dir);
  static std::wstring app_data_dir();
  static std::string default_music_dir();

  static AppConfig load();
  static bool save(const AppConfig& cfg);
};

}  // namespace muziko
