#pragma once

#include "core/models.hpp"

#include <string>
#include <vector>

namespace muziko {

class MuzikoClient {
 public:
  static bool invoke(const std::string& op, json::Object args, json::Value& res, std::string& err);

  bool set_remote(const std::string& url, std::string& err);
  bool fetch_health(ServiceSummary& out, std::string& err);
  bool fetch_local(const std::string& q, const std::string& dir,
                   int offset, int limit, bool with_dirs,
                   LocalLibraryPage& out, std::string& err);
  bool search_online(const std::string& source, const std::string& q, int limit, int offset,
                     std::vector<TrackItem>& out, bool& has_more_out, std::string& err,
                     std::vector<std::string>* incomplete_out = nullptr);
  bool fetch_boards_with_first(int limit, BoardsResult& out, std::string& err);
  bool fetch_board_tracks(const std::string& id, int limit, int offset,
                          std::vector<TrackItem>& out, bool& has_more_out, std::string& err,
                          const std::string& query = "");
  bool fetch_online_playlists(const std::string& source, const std::string& query, bool mine,
                              int limit, int offset, std::vector<TrackItem>& out, bool& has_more_out, std::string& err, bool refresh = false);
  bool fetch_online_playlist_detail(const std::string& source, const std::string& id,
                                    const std::string& input, int limit, int offset,
                                    TrackItem& playlist_out, std::vector<TrackItem>& tracks_out, std::string& err);
  bool export_playlist(const std::string& target_source, const std::string& name,
                       const std::vector<TrackItem>& tracks, std::string& msg_out,
                       std::string& err, const std::string& dir = "",
                       const std::string& from_source = "",
                       const std::string& from_id = "");
  std::string fetch_export_progress(const std::string& target_source);
  bool fetch_radios(std::vector<TrackItem>& out, std::string& err);
  bool fetch_radio_boards(const std::string& id, int limit, const std::string& country,
                          RadioBoardsResult& out, std::string& err);
  bool fetch_podcasts(std::vector<PodcastFeed>& out, std::string& err);
  bool fetch_podcast_boards(const std::string& genre, int limit, const std::string& country,
                            PodcastBoardsResult& out, std::string& err);
  bool fetch_podcast_episodes(const std::string& id, const std::string& url,
                              PodcastFeed& feed_out,
                              std::vector<TrackItem>& episodes_out,
                              std::string& err);
  bool resolve_podcast_input(const std::string& input, int limit, const std::string& country,
                             PodcastResolveResult& out, std::string& err);
  bool resolve_radio_input(const std::string& input, int limit, const std::string& country,
                           RadioResolveResult& out, std::string& err);

  bool resolve_playback_uri(const TrackItem& track, AudioQuality quality,
                            std::string& uri_out, std::string& err,
                            bool fresh = false, bool proxy = false,
                            const TrackItem* next = nullptr);
  bool fetch_lyric(const TrackItem& track, std::vector<LyricLine>& lines_out, std::string& err);
  bool fetch_pic(const TrackItem& track, std::string& pic_url_out, std::string& err);
  bool fetch_local_pic_bytes(const std::string& file, std::vector<uint8_t>& bytes_out,
                             std::string& err);

  bool fetch_vips(std::vector<VIPStatus>& out, std::string& err);
  bool save_vip(const std::string& platform, const std::string& cookie,
                const std::string& nickname, std::vector<VIPStatus>& out,
                std::string& err);
  bool delete_vip(const std::string& platform, std::vector<VIPStatus>& out,
                  std::string& err);
  bool start_vip_qr(const std::string& platform, VIPQRStart& out, std::string& err);
  bool poll_vip_qr(const std::string& platform, const std::string& id,
                   VIPQRPoll& out, std::string& err);
  bool transfer_export(const std::string& kind, TransferExportResult& out, std::string& err);
  bool transfer_import(const std::string& kind, const std::string& text,
                       TransferImportResult& out, std::string& err, bool probe = false);
  bool transfer_start(const std::string& kind, TransferStartResult& out, std::string& err);
  bool transfer_poll(const std::string& id, TransferPollResult& out, std::string& err);

  std::vector<bool> check_downloaded(const std::vector<TrackItem>& tracks, const std::string& dir = "");
  bool download_track(const TrackItem& track, AudioQuality quality,
                      std::string& saved_path_out, std::string& err, const std::string& dir = "");
  bool rescan(std::string& err);
  bool delete_local_track(const std::string& file, std::string& err);

  struct SourceRow { std::string id, label; bool on = false; };
  struct SourcesResult {
    std::vector<SourceRow> rows;
    std::string json, tianshu, health_message, health_focus;
    bool has_health = false;
    ServiceSummary health;
    bool has_health_vips = false;
    std::vector<VIPStatus> health_vips;
  };
  struct SourcesRequest {
    std::string raw, toggle, del, move;
    bool use_default = false, preview = false;
  };
  bool manage_sources(const SourcesRequest& req, SourcesResult& out, std::string& err);
  bool check_update(bool force, UpdateInfo& out, std::string& err);

  bool download_update(const std::string& url, const std::string& dest_path,
                       const std::string& sha256, std::string& err);
};

}  // namespace muziko
