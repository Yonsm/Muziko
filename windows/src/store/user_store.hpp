#pragma once

#include "core/json.hpp"
#include "core/models.hpp"

#include <map>
#include <string>
#include <vector>

namespace muziko {

/// 跨端统一的个人数据与偏好：单个 muziko.json（UTF-8 JSON 对象，无版本包装）。
/// 缺失的键使用默认值；本端不认识的键在保存时原样保留。
class UserStore {
 public:
  // 与 Web / Android / Apple / Linux 的数量上限保持一致，保证导出的文件可被任意一端导入。
  static constexpr size_t kMaxQueue = 500;
  static constexpr size_t kMaxHistory = 100;
  static constexpr size_t kMaxFavorites = 500;
  static constexpr size_t kMaxPlaylists = 50;
  static constexpr size_t kMaxPlaylistItems = 500;
  static constexpr size_t kMaxProgress = 200;
  static constexpr size_t kMaxSearchHistory = 8;

  // 偏好
  std::string theme = "auto";  // auto | porcelain | obsidian | gold-auto | paper | gold | mint-auto | mint | forest
  std::string tab = "online";    // online | library | podcast | radio | mine
  double volume = 0.85;          // 0..1，0 即静音
  PlayMode play_mode = PlayMode::List;
  int speed_idx = 0;             // 0..3，对应 PlaybackController::kSpeedSteps 下标
  AudioQuality quality = AudioQuality::High;
  std::string online_source;
  std::string mine_tab = "fav";  // fav | localpls | cloud:<src> | podcast | radio | hist
  std::string podcast_source;
  std::string radio_source;
  std::string podcast_country = "cn";
  std::string radio_country;
  std::string sort;              // "" | "title" | "artist"
  bool force_proxy = false;
  std::string ignored_update_version;
  bool auto_check_update = true;

  // 用户数据
  std::vector<TrackItem> favorites;
  std::vector<TrackItem> history;
  std::vector<PlaylistInfo> playlists;
  std::vector<TrackItem> queue;
  int queue_index = -1;
  double queue_time = 0.0;
  std::map<std::string, ProgressEntry> progress;
  std::vector<std::string> search_history;
  std::vector<std::string> podcast_history;
  std::vector<std::string> radio_history;
  std::vector<PodcastFeed> podcast_subs;
  std::vector<TrackItem> podcast_fav_episodes;
  std::vector<TrackItem> radio_subs;

  bool muted() const { return volume <= 0.001; }

  void load();
  bool save() const;
  bool save_queue() const;

  void record_search(const std::string& q);
  void remove_search_history_item(const std::string& q);
  void clear_search_history();
  void record_podcast_search(const std::string& q);
  void remove_podcast_history_item(const std::string& q);
  void clear_podcast_history();
  void record_radio_search(const std::string& q);
  void remove_radio_history_item(const std::string& q);
  void clear_radio_history();

  bool is_favorite(const std::string& key) const;
  bool toggle_favorite(const TrackItem& track);
  void record_history(const TrackItem& track);
  void clear_history();
  void save_progress(const std::string& key, double pos, double dur);

  std::string create_playlist(const std::string& name);
  bool rename_playlist(const std::string& id, const std::string& new_name);
  void delete_playlist(const std::string& id);
  void add_to_playlist(const std::string& id, const TrackItem& track);
  void add_tracks_to_playlist(const std::string& id, const std::vector<TrackItem>& tracks);
  void remove_from_playlist(const std::string& id, const std::string& track_key);
  bool remove_track_references(const std::string& key);

  void add_podcast_sub(const PodcastFeed& feed);
  bool is_podcast_subscribed(const std::string& url) const;
  bool toggle_podcast_sub(const PodcastFeed& feed);
  bool is_radio_subscribed(const std::string& key, const std::string& url = "") const;
  bool toggle_radio_sub(const TrackItem& track);

  bool clear_all();
  bool reload_from_core();

  static std::string normalize_podcast_source(const std::string& raw);
  static std::string normalize_radio_source(const std::string& raw);

 private:
  bool apply_snapshot(const json::Value* root);
  void apply_from_root(const json::Value& root);
  void record_history_key(const char* key, std::vector<std::string>& list, const std::string& q);
  void remove_history_key(const char* key, std::vector<std::string>& list, const std::string& q);
  void clear_history_key(const char* key, std::vector<std::string>& list);
};

}  // namespace muziko
