#pragma once

#include <climits>
#include <cstdint>
#include <string>

namespace muziko {

/// 关闭主窗口按钮行为。
enum class CloseBehavior {
  Smart = 0,       // 播放中最小化到托盘，暂停/空闲时直接退出
  MinimizeToTray,  // 总是最小化到托盘
  Exit,            // 直接退出
};

inline std::string close_behavior_to_raw(CloseBehavior b) {
  switch (b) {
    case CloseBehavior::MinimizeToTray: return "tray";
    case CloseBehavior::Exit: return "exit";
    default: return "smart";
  }
}

inline CloseBehavior close_behavior_from_raw(const std::string& raw,
                                             bool fallback_minimize_to_tray = true) {
  if (raw == "tray" || raw == "minimize_to_tray") return CloseBehavior::MinimizeToTray;
  if (raw == "exit" || raw == "quit") return CloseBehavior::Exit;
  if (raw == "smart") return CloseBehavior::Smart;
  return fallback_minimize_to_tray ? CloseBehavior::Smart : CloseBehavior::Exit;
}

/// 仅设备本地设置；跨端共享的用户数据与播放偏好统一由 UserStore 写入 muziko.json。
struct AppConfig {
  std::string music_dir;
  bool minimize_to_tray = true;
  CloseBehavior close_behavior = CloseBehavior::Smart;
  int window_x = INT_MIN, window_y = INT_MIN, window_w = 1120, window_h = 740;
  bool window_max = false;
  int64_t last_update_check_at = 0;

  void set_close_behavior(CloseBehavior b) {
    close_behavior = b;
    minimize_to_tray = (b != CloseBehavior::Exit);
  }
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
