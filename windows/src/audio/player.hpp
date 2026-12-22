#pragma once

#include "audio/smtc.hpp"
#include "core/models.hpp"
#include "core/muziko_client.hpp"
#include "store/user_store.hpp"

#include <mfmediaengine.h>
#include <windows.h>
#include <wrl/client.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace muziko {

inline constexpr UINT WM_APP_PLAYBACK_EVENT = WM_APP + 102;
inline constexpr UINT WM_APP_RESOLVE_RESULT = WM_APP + 103;
inline constexpr UINT WM_APP_LYRIC_RESULT = WM_APP + 104;
inline constexpr UINT WM_APP_PIC_RESULT = WM_APP + 105;
inline constexpr UINT WM_APP_NETWORK_CHANGE = WM_APP + 109;

struct ResolvePayload {
  uint32_t seq = 0;
  bool ok = false;
  std::string uri;
  std::string err;
};

struct StringPayload {
  uint32_t seq = 0;
  std::string text;
};

struct LyricLinesPayload {
  uint32_t seq = 0;
  std::vector<LyricLine> lines;
};

class PlaybackController {
 public:
  static constexpr double kSpeedSteps[4] = {1.0, 1.25, 1.5, 2.0};
  static constexpr int kSleepSteps[4] = {0, 15, 30, 60};

  using StateChangedCb = std::function<void()>;
  using ToastCb = std::function<void(const std::string& msg, bool is_error)>;

  explicit PlaybackController(UserStore& store);
  ~PlaybackController();

  void configure(HWND hwnd, StateChangedCb on_change, ToastCb on_toast);
  bool ensure_init();
  void shutdown();

  const TrackItem* current_track() const;
  bool is_playing() const { return is_playing_; }
  bool is_buffering() const { return is_buffering_; }
  bool is_proxied() const { return is_proxied_; }
  double position() const { return position_; }
  double duration() const { return duration_; }
  double current_speed() const { return kSpeedSteps[user_store_.speed_idx]; }
  int sleep_minutes() const { return sleep_minutes_; }
  int sleep_remaining_secs() const;
  const std::string& active_cover() const { return active_cover_; }
  const std::vector<LyricLine>& lyrics() const { return lyrics_; }
  int active_lyric_idx() const { return active_lyric_idx_; }

  void play_list(const std::vector<TrackItem>& tracks, int start_index);
  bool play_insert_next(const TrackItem& track);
  bool enqueue_next(const TrackItem& track);
  void remove_from_queue(int idx);
  bool move_queue_item(int from_idx, int to_idx);
  void shuffle_queue();
  void clear_queue();
  void on_queue_replaced();

  void play_index(int idx, bool allow_queue_resume = false);
  void play();
  void pause();
  void toggle_play();
  void stop();
  void play_previous();
  void play_next(bool auto_ended = false);
  void seek(double sec);

  PlayMode cycle_play_mode();
  double cycle_speed();
  void set_quality(AudioQuality q);
  void set_volume(double vol);
  void toggle_mute();
  void cycle_sleep_timer();
  bool toggle_favorite(const TrackItem& track);

  void tick();  // 主线程 250ms 定时器驱动进度、歌词与睡眠定时
  void on_media_event(DWORD mf_event, uint32_t source_gen);
  void on_network_change();
  void on_resolve_result(uint32_t seq, bool ok, const std::string& uri, const std::string& err);
  void on_lyric_result(uint32_t seq, std::vector<LyricLine> lines);
  void on_pic_result(uint32_t seq, const std::string& pic_url);

  struct WorkerGate {
    std::atomic<bool> alive{true};
    std::atomic<HWND> hwnd{nullptr};
    std::atomic<uint32_t> source_gen{0};
    std::atomic<int> active_workers{0};
    std::atomic<bool> has_pending_smtc_seek{false};
    std::atomic<int64_t> pending_smtc_seek_ms{0};
    std::mutex mu;
    std::condition_variable cv;
  };

 private:
  void stop_engine_audio();
  void start_engine_uri(const std::string& uri, const TrackItem& track);
  void save_current_progress(bool force);
  void sync_smtc_timeline(bool force);
  void handle_failure(uint32_t seq, const std::string& msg);
  bool peek_next_online_track(int idx, TrackItem& out) const;
  void start_network_monitor();
  void stop_network_monitor();
  void pause_for_offline(const std::string& msg);
  void dispatch_track_resolve(uint32_t seq, const TrackItem& track, int retry_stage = 0,
                              bool fresh = false, bool proxy = false, AudioQuality quality_override = AudioQuality::High,
                              bool use_quality_override = false);
  double get_buffered_end() const;
  void arm_stall_timer(const TrackItem* track);

  UserStore& user_store_;
  SmtcController smtc_;

  std::shared_ptr<WorkerGate> gate_;
  HWND hwnd_ = nullptr;
  bool mf_started_ = false;
  Microsoft::WRL::ComPtr<IMFMediaEngine> engine_;
  StateChangedCb on_change_;
  ToastCb on_toast_;

  bool is_playing_ = false;
  bool is_buffering_ = false;
  bool is_proxied_ = false;
  double position_ = 0.0;
  double duration_ = 0.0;
  int sleep_minutes_ = 0;
  int64_t sleep_end_unix_ = 0;
  double last_non_zero_vol_ = 0.85;
  double pending_resume_ = 0.0;
  int consec_errors_ = 0;
  int64_t last_progress_save_ = 0;
  int64_t volume_dirty_since_ = 0;
  int64_t buffering_since_ = 0;
  int64_t stall_limit_secs_ = 12;
  double stall_start_buffered_ = 0.0;
  bool stall_extended_ = false;

  HANDLE net_iface_notify_ = nullptr;
  HANDLE net_addr_notify_ = nullptr;
  bool is_network_satisfied_ = true;
  uint64_t network_sig_ = 0;
  uint64_t loaded_network_sig_ = 0;
  bool user_wants_to_play_ = false;
  bool waiting_for_network_recovery_ = false;
  bool resolve_in_flight_ = false;
  uint64_t offline_debounce_until_ms_ = 0;
  uint32_t offline_debounce_seq_ = 0;
  uint64_t last_net_refresh_ms_ = 0;

  uint64_t last_switch_ms_ = 0;
  uint64_t last_smtc_timeline_ms_ = 0;
  uint32_t pending_resolve_seq_ = 0;
  uint64_t pending_resolve_until_ms_ = 0;
  int shuffle_next_idx_ = -1;

  // 严格记录当前 position_/duration_ 归属的曲目 key 与 kind，防止切歌/替换队列串写进度
  std::string playing_track_key_;
  std::string playing_track_kind_;

  uint32_t play_seq_ = 0;
  uint32_t recorded_history_gen_ = 0;
  int retry_stage_ = 0;
  bool used_quality_fallback_ = false;
  std::string active_cover_;
  std::vector<LyricLine> lyrics_;
  int active_lyric_idx_ = -1;
};

}  // namespace muziko
