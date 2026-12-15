#pragma once

#include "core/models.hpp"

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

namespace muziko {

/// 对接 Windows SystemMediaTransportControls (SMTC)，支持锁屏封面与媒体键。
class SmtcController {
 public:
  using ActionCallback = std::function<void()>;
  using SeekCallback = std::function<void(double)>;

  SmtcController();
  ~SmtcController();

  bool init(HWND hwnd, ActionCallback on_play, ActionCallback on_pause,
            ActionCallback on_next, ActionCallback on_prev,
            ActionCallback on_stop = nullptr,
            SeekCallback on_seek = nullptr);
  void shutdown();

  void update_track(const TrackItem* track, bool is_playing, const std::string& cover_url = "");
  void update_playback_state(bool is_playing, bool stopped = false);
  void update_timeline(double position_sec, double duration_sec, bool is_live);

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace muziko
