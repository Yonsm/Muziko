#include "core/muziko_client.hpp"
#include "core/muziko_bridge.hpp"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif


namespace muziko {

namespace {

void parse_vips(const json::Value& res, std::vector<VIPStatus>& out) {
  out.clear();
  if (auto arr = res.get("vips") ? res.get("vips")->as_array() : nullptr) {
    for (const auto& a : *arr) {
      VIPStatus st;
      st.platform = a.str("platform");
      st.name = a.str("name");
      st.logged_in = a.boolean("loggedIn");
      st.nickname = a.str("nickname");
      st.vip_label = a.str("vipLabel");
      st.token_state = a.str("tokenState", "none");
      st.token_reason = a.str("tokenReason");
      st.cookie = a.str("cookie");
      out.push_back(std::move(st));
    }
  }
}

void parse_transfer_import(const json::Value& res, const std::string& fallback_kind, TransferImportResult& out) {
  out.kind = res.str("kind", fallback_kind);
  if (auto* h = res.get("health")) {
    out.health_message = h->str("message");
    out.health_focus = h->str("focus");
  }
  if (res.get("vips") != nullptr) {
    out.has_vips = true;
    parse_vips(res, out.vips);
  }
}

void parse_tracks_array(const json::Value* arr_val, const std::string& default_kind,
                        std::vector<TrackItem>& out) {
  out.clear();
  if (!arr_val) return;
  auto arr = arr_val->as_array();
  if (!arr) return;
  out.reserve(arr->size());
  for (const auto& item : *arr) {
    TrackItem t;
    if (TrackItem::from_json(item, t, default_kind)) {
      if (t.kind.empty()) t.kind = default_kind;
      out.push_back(std::move(t));
    }
  }
}


}  // namespace

bool MuzikoClient::set_remote(const std::string& url, std::string& err) {
  json::Object args;
  args["url"] = url;
  json::Value res;
  return MuzikoBridge::instance().invoke("set_remote", args, res, err);
}

namespace {
void parse_health_summary(const json::Value& res, ServiceSummary& out) {
  out = ServiceSummary{};
  out.root_dir = res.str("root");
  if (auto h = res.get("health")) {
    out.library_scanning = h->boolean("libraryScanning");
    out.library_status = h->str("libraryStatus", "ready");
    out.remote_url = h->str("remoteUrl");
    out.read_only = h->boolean("readOnly", false);
    out.remote_error = h->str("remoteError");
    if (auto arr = h->get("sources") ? h->get("sources")->as_array() : nullptr) {
      for (const auto& s : *arr) {
        std::string v = s.as_string();
        if (!v.empty()) out.sources.push_back(std::move(v));
      }
    } else {
      out.sources.push_back("library");
    }
    bool feat_online = out.has_source_tab("online");
    bool feat_podcast = out.has_source_tab("podcast");
    bool feat_radio = out.has_source_tab("radio");
    if (feat_online) {
      if (auto srcs = h->get("onlineSources")) {
        if (auto arr = srcs->as_array()) {
          for (const auto& s : *arr) out.online_sources.push_back(s.as_string());
        }
      }
    }
    if (auto sm = h->get("sourceMeta")) {
      if (auto arr = sm->as_array()) {
        for (const auto& m : *arr) {
          SourceMeta meta;
          meta.id = m.str("id");
          if (meta.id.empty()) continue;
          meta.kind = m.str("kind");
          meta.name = m.str("name");
          meta.short_name = m.str("short");
          meta.region = m.boolean("region");
          if (auto r = m.get("regions")) {
            if (auto rarr = r->as_array()) {
              for (const auto& rv : *rarr) {
                std::string code = rv.as_string();
                if (!code.empty()) meta.regions.push_back(std::move(code));
              }
            }
          }
          meta.remote = m.boolean("remote");
          meta.login_mode = m.str("loginMode", "none");
          meta.login_url = m.str("loginUrl");
          meta.supports_qr = m.boolean("supportsQr");
          meta.manual_hint = m.str("manualHint");
          meta.has_playlists = m.boolean("hasPlaylists");
          meta.has_user_playlists = m.boolean("hasUserPlaylists");
          meta.can_export_playlist = m.boolean("canExportPlaylist");
          meta.playlist_name = m.str("playlistName");
          out.source_meta.push_back(std::move(meta));
        }
        {
          std::lock_guard<std::mutex> lk(global_source_names_mutex());
          auto& names = global_source_names();
          names.clear();
          for (const auto& m : out.source_meta) {
            std::string label = !m.short_name.empty() ? m.short_name : (!m.name.empty() ? m.name : m.id);
            names[m.kind.empty() ? m.id : (m.kind + ":" + m.id)] = std::move(label);
          }
        }
      }
    }
    if (feat_podcast) {
      if (auto srcs = h->get("podcastSources")) {
        if (auto arr = srcs->as_array()) {
          for (const auto& s : *arr) {
            std::string v = s.as_string();
            if (!v.empty()) out.podcast_sources.push_back(std::move(v));
          }
        }
      }
    }
    if (feat_radio) {
      if (auto srcs = h->get("radioSources")) {
        if (auto arr = srcs->as_array()) {
          for (const auto& s : *arr) {
            std::string v = s.as_string();
            if (!v.empty()) out.radio_sources.push_back(std::move(v));
          }
        }
      }
    }
  }
}

std::string default_lang_code() {
#ifdef _WIN32
  return (PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_CHINESE) ? "zh" : "en";
#else
  return "zh";
#endif
}
}  // namespace

bool MuzikoClient::fetch_health(ServiceSummary& out, std::string& err) {
  json::Object args;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("health", args, res, err)) return false;
  parse_health_summary(res, out);
  return true;
}

bool MuzikoClient::fetch_local(const std::string& q, const std::string& dir,
                               int offset, int limit, bool with_dirs,
                               LocalLibraryPage& out, std::string& err) {
  json::Object args;
  args["q"] = q;
  args["dir"] = dir;
  args["offset"] = offset;
  args["limit"] = limit;
  args["dirs"] = with_dirs;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("library", args, res, err)) return false;

  out = LocalLibraryPage{};
  if (auto tr = res.get("transfer"); tr && tr->as_object()) {
    out.has_transfer = true;
    parse_transfer_import(*tr, "", out.transfer);
    return true;
  }
  parse_tracks_array(res.get("tracks"), "library", out.tracks);
  for (auto& t : out.tracks) if (t.kind != "playlist") t.kind = "library";
  out.total = res.integer("total");
  out.scanning = res.boolean("scanning");
  out.root = res.str("root");
  if (auto dirs = res.get("dirs")) {
    if (auto arr = dirs->as_array()) {
      for (const auto& d : *arr) out.dirs.push_back(d.as_string());
    }
  }
  if (auto dc = res.get("dirCounts")) {
    if (auto obj = dc->as_object()) {
      for (const auto& [k, v] : *obj) out.dir_counts[k] = v.as_int();
    }
  }
  return true;
}

bool MuzikoClient::search_online(const std::string& source, const std::string& q,
                                 int limit, int offset, std::vector<TrackItem>& out,
                                 bool& has_more_out, std::string& err,
                                 std::vector<std::string>* incomplete_out) {
  if (incomplete_out) incomplete_out->clear();
  json::Object args;
  args["source"] = source;
  args["q"] = q;
  args["limit"] = limit;
  args["lang"] = default_lang_code();
  if (offset > 0) args["offset"] = offset;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("search", args, res, err)) return false;
  parse_tracks_array(res.get("tracks"), "online", out);
  has_more_out = res.boolean("hasMore", false);
  if (incomplete_out) {
    if (auto* inc = res.get("incomplete")) {
      if (auto* arr = inc->as_array()) {
        for (const auto& v : *arr) {
          std::string s = v.as_string();
          if (!s.empty()) incomplete_out->push_back(std::move(s));
        }
      }
    }
  }
  if (out.empty()) {
    std::string top_err = res.str("error");
    if (top_err.empty()) {
      if (auto* errs = res.get("errors")) {
        if (auto* obj = errs->as_object()) {
          for (const auto& kv : *obj) {
            std::string v = kv.second.as_string();
            if (!v.empty()) { top_err = std::move(v); break; }
          }
        }
      }
    }
    if (!top_err.empty()) {
      err = std::move(top_err);
      return false;
    }
  }
  return true;
}

bool MuzikoClient::fetch_boards_with_first(int limit, BoardsResult& out, std::string& err) {
  json::Object args;
  args["lang"] = default_lang_code();
  if (limit > 0) {
    args["first"] = true;
    args["limit"] = limit;
  }
  json::Value res;
  if (!MuzikoBridge::instance().invoke("boards", args, res, err)) return false;
  out = BoardsResult{};
  if (auto arr = res.get("boards") ? res.get("boards")->as_array() : nullptr) {
    for (const auto& b : *arr) {
      BoardInfo info;
      info.id = b.str("id");
      info.name = b.str("name");
      info.source = b.str("source");
      info.kind = b.str("kind");
      if (!info.id.empty()) out.boards.push_back(std::move(info));
    }
  }
  if (auto bd = res.get("board")) out.first_board_id = bd->str("id");
  parse_tracks_array(res.get("tracks"), "online", out.tracks);
  out.has_more = res.boolean("hasMore", false);
  out.first_error = res.str("firstError");
  return true;
}

bool MuzikoClient::fetch_board_tracks(const std::string& id, int limit, int offset,
                                      std::vector<TrackItem>& out, bool& has_more_out, std::string& err,
                                      const std::string& query) {
  json::Object args;
  args["id"] = id;
  args["limit"] = limit;
  args["offset"] = offset;
  args["lang"] = default_lang_code();
  if (!query.empty()) args["q"] = query;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("board", args, res, err)) return false;
  parse_tracks_array(res.get("tracks"), "online", out);
  has_more_out = res.boolean("hasMore", false);
  return true;
}

bool MuzikoClient::fetch_online_playlists(const std::string& source, const std::string& query, bool mine,
                                          int limit, int offset, std::vector<TrackItem>& out, bool& has_more_out, std::string& err, bool refresh) {
  json::Object args;
  args["limit"] = limit;
  args["offset"] = offset < 0 ? 0 : offset;
  args["mine"] = mine;
  if (refresh) args["refresh"] = true;
  args["lang"] = default_lang_code();
  if (!source.empty()) args["source"] = source;
  if (!query.empty()) args["q"] = query;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("playlists", args, res, err)) return false;
  parse_tracks_array(res.get("tracks"), "playlist", out);
  has_more_out = res.boolean("hasMore", false);
  return true;
}

bool MuzikoClient::fetch_online_playlist_detail(const std::string& source, const std::string& id,
                                                const std::string& input, int limit, int offset,
                                                TrackItem& playlist_out, std::vector<TrackItem>& tracks_out, std::string& err) {
  json::Object args;
  args["limit"] = limit;
  args["offset"] = offset < 0 ? 0 : offset;
  args["lang"] = default_lang_code();
  if (!source.empty()) args["source"] = source;
  if (!id.empty()) args["id"] = id;
  if (!input.empty()) args["input"] = input;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("playlist", args, res, err)) return false;
  playlist_out = TrackItem{};
  if (auto pl = res.get("playlist")) TrackItem::from_json(*pl, playlist_out, "playlist");
  std::string def_kind = "online";
  if (auto arr = res.get("tracks") ? res.get("tracks")->as_array() : nullptr; arr && !arr->empty() && !(*arr)[0].str("file").empty()) def_kind = "library";
  parse_tracks_array(res.get("tracks"), def_kind, tracks_out);
  return true;
}

bool MuzikoClient::export_playlist(const std::string& target_source, const std::string& name,
                                   const std::vector<TrackItem>& tracks, std::string& msg_out,
                                   std::string& err, const std::string& dir,
                                   const std::string& lang, const std::string& from_source,
                                   const std::string& from_id) {
  json::Object args;
  args["source"] = target_source;
  args["lang"] = lang;
  if (!dir.empty()) {
    args["dir"] = dir;
  } else if (!from_source.empty() && !from_id.empty()) {
    args["fromSource"] = from_source;
    args["fromId"] = from_id;
    args["name"] = name;
  } else {
    json::Array arr;
    for (const auto& t : tracks) {
      if (t.kind == "podcast" || t.kind == "radio" || t.title.empty()) continue;
      json::Object o;
      o["source"] = t.source; o["rid"] = t.rid; o["title"] = t.title; o["artist"] = t.artist;
      arr.push_back(std::move(o));
    }
    args["name"] = name;
    args["tracks"] = std::move(arr);
  }
  json::Value res;
  if (!MuzikoBridge::instance().invoke("playlist_export", args, res, err)) return false;
  msg_out = res.str("message");
  return true;
}

std::string MuzikoClient::fetch_export_progress(const std::string& target_source, const std::string& lang) {
  json::Object args;
  args["source"] = target_source;
  args["lang"] = lang;
  json::Value res; std::string err;
  if (!MuzikoBridge::instance().invoke("playlist_export_status", args, res, err)) return {};
  return res.boolean("active") ? res.str("message") : std::string{};
}

bool MuzikoClient::fetch_radios(std::vector<TrackItem>& out, std::string& err) {
  json::Object args;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("radios", args, res, err)) return false;
  parse_tracks_array(res.get("list") ? res.get("list") : res.get("stations"), "radio", out);
  for (auto& t : out) t.kind = "radio";
  return true;
}

bool MuzikoClient::fetch_radio_boards(const std::string& id, int limit, const std::string& country,
                                      RadioBoardsResult& out, std::string& err) {
  json::Object args;
  args["id"] = id;
  args["limit"] = limit;
  args["lang"] = default_lang_code();
  if (!country.empty()) args["country"] = country;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("radios_boards", args, res, err)) return false;
  out = RadioBoardsResult{};
  if (auto arr = res.get("boards") ? res.get("boards")->as_array() : nullptr) {
    for (const auto& b : *arr) {
      RadioBoard rb;
      rb.id = b.str("id");
      rb.name = b.str("name");
      if (!rb.name.empty()) out.boards.push_back(std::move(rb));
    }
  }
  if (auto carr = res.get("countries") ? res.get("countries")->as_array() : nullptr) {
    for (const auto& c : *carr) {
      CountryOption opt;
      opt.id = c.str("code");
      if (opt.id.empty()) opt.id = c.str("id");
      opt.name = c.str("name");
      if (!opt.name.empty()) out.countries.push_back(std::move(opt));
    }
  }
  parse_tracks_array(res.get("list") ? res.get("list") : res.get("stations"), "radio", out.stations);
  for (auto& t : out.stations) t.kind = "radio";
  return true;
}


bool MuzikoClient::fetch_podcasts(std::vector<PodcastFeed>& out, std::string& err) {
  json::Object args;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("podcasts", args, res, err)) return false;
  out.clear();
  const json::Value* feeds_val = res.get("list") ? res.get("list") : res.get("feeds");
  if (auto arr = feeds_val ? feeds_val->as_array() : nullptr) {
    for (const auto& item : *arr) {
      PodcastFeed f;
      if (PodcastFeed::from_json(item, f)) out.push_back(std::move(f));
    }
  }
  return true;
}

bool MuzikoClient::fetch_podcast_boards(const std::string& genre, int limit, const std::string& country,
                                        PodcastBoardsResult& out, std::string& err) {
  json::Object args;
  args["limit"] = limit;
  args["lang"] = default_lang_code();
  if (!genre.empty()) args["genre"] = genre;
  if (!country.empty()) args["country"] = country;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("podcasts_boards", args, res, err)) return false;
  out = PodcastBoardsResult{};
  if (auto arr = res.get("boards") ? res.get("boards")->as_array() : nullptr) {
    for (const auto& b : *arr) {
      PodcastBoard pb;
      pb.id = b.str("id");
      pb.name = b.str("name");
      if (!pb.name.empty()) out.boards.push_back(std::move(pb));
    }
  }
  const json::Value* feeds_val = res.get("list") ? res.get("list") : res.get("feeds");
  if (auto arr = feeds_val ? feeds_val->as_array() : nullptr) {
    for (const auto& item : *arr) {
      PodcastFeed f;
      if (PodcastFeed::from_json(item, f)) out.feeds.push_back(std::move(f));
    }
  }
  return true;
}

bool MuzikoClient::fetch_podcast_episodes(const std::string& id, const std::string& url,
                                          PodcastFeed& feed_out,
                                          std::vector<TrackItem>& episodes_out,
                                          std::string& err) {
  json::Object args;
  args["id"] = id;
  args["url"] = url;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("podcast", args, res, err)) return false;
  if (auto f = res.get("feed")) PodcastFeed::from_json(*f, feed_out);
  parse_tracks_array(res.get("episodes"), "podcast", episodes_out);
  for (auto& t : episodes_out) {
    t.kind = "podcast";
    t.feed_url = feed_out.url.empty() ? url : feed_out.url;
    t.feed_name = feed_out.name;
  }
  return true;
}

bool MuzikoClient::resolve_podcast_input(const std::string& input, int limit,
                                         const std::string& country,
                                         PodcastResolveResult& out, std::string& err) {
  json::Object args;
  args["input"] = input;
  args["limit"] = limit;
  args["lang"] = default_lang_code();
  if (!country.empty()) args["country"] = country;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("podcast_resolve", args, res, err)) return false;
  out = PodcastResolveResult{};
  out.mode = res.str("mode", "search");
  if (auto arr = res.get("list") ? res.get("list")->as_array() : nullptr) {
    for (const auto& item : *arr) {
      PodcastFeed f;
      if (PodcastFeed::from_json(item, f)) out.list.push_back(std::move(f));
    }
  }
  if (auto f = res.get("feed")) out.has_feed = PodcastFeed::from_json(*f, out.feed);
  parse_tracks_array(res.get("episodes"), "podcast", out.episodes);
  for (auto& t : out.episodes) {
    t.kind = "podcast";
    if (out.has_feed) { t.feed_url = out.feed.url; t.feed_name = out.feed.name; }
  }
  return true;
}

bool MuzikoClient::resolve_radio_input(const std::string& input, int limit,
                                       const std::string& country,
                                       RadioResolveResult& out, std::string& err) {
  json::Object args;
  args["input"] = input;
  args["limit"] = limit;
  args["lang"] = default_lang_code();
  if (!country.empty()) args["country"] = country;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("radio_resolve", args, res, err)) return false;
  out = RadioResolveResult{};
  out.mode = res.str("mode", "search");
  parse_tracks_array(res.get("list"), "radio", out.list);
  for (auto& t : out.list) t.kind = "radio";
  return true;
}

bool MuzikoClient::resolve_playback_uri(const TrackItem& track, AudioQuality quality,
                                        std::string& uri_out, std::string& err,
                                        bool fresh, bool proxy, const TrackItem* next) {
  json::Object args;
  args["kind"] = track.kind;
  args["source"] = track.source;
  args["rid"] = track.rid;
  args["quality"] = quality_to_raw(quality);
  args["title"] = track.title;
  args["artist"] = track.artist;
  args["url"] = track.url;
  args["directUrl"] = track.direct_url;
  args["proxyHeaders"] = true;
  if (fresh) args["fresh"] = true;
  if (proxy) args["proxy"] = true;
  if (next) {
    json::Object n;
    n["kind"] = next->kind; n["source"] = next->source; n["rid"] = next->rid;
    n["quality"] = quality_to_raw(quality); n["title"] = next->title; n["artist"] = next->artist;
    args["next"] = std::move(n);
  }
  if (track.kind == "library") args["file"] = track.rid;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("url", args, res, err)) return false;
  uri_out = res.str("url");
  if (uri_out.empty()) {
    err = "未获取到播放链接";
    return false;
  }
  return true;
}

bool MuzikoClient::fetch_lyric(const TrackItem& track, std::vector<LyricLine>& lines_out, std::string& err) {
  json::Object args;
  args["source"] = track.source;
  args["rid"] = track.rid;
  args["q"] = track.title + " " + track.artist;
  args["file"] = track.kind == "library" ? track.rid : "";
  json::Value res;
  if (!MuzikoBridge::instance().invoke("lyric", args, res, err)) return false;
  lines_out.clear();
  if (auto arr = res.get("lines") ? res.get("lines")->as_array() : nullptr) {
    lines_out.reserve(arr->size());
    for (const auto& item : *arr) {
      std::string text = item.str("text");
      if (!text.empty()) lines_out.push_back(LyricLine{item.number("t", 0.0), std::move(text)});
    }
  }
  return true;
}

bool MuzikoClient::fetch_pic(const TrackItem& track, std::string& pic_url_out, std::string& err) {
  json::Object args;
  args["source"] = track.source;
  args["rid"] = track.rid;
  args["q"] = track.title + " " + track.artist;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("pic", args, res, err)) return false;
  pic_url_out = res.str("pic");
  return true;
}

bool MuzikoClient::fetch_local_pic_bytes(const std::string& file,
                                         std::vector<uint8_t>& bytes_out,
                                         std::string& err) {
  return MuzikoBridge::instance().read_library_pic(file, bytes_out, err);
}

bool MuzikoClient::fetch_vips(std::vector<VIPStatus>& out, std::string& err) {
  json::Value res;
  if (!MuzikoBridge::instance().invoke("vip", {}, res, err)) return false;
  parse_vips(res, out);
  return true;
}

bool MuzikoClient::save_vip(const std::string& platform, const std::string& cookie,
                            const std::string& nickname, std::vector<VIPStatus>& out,
                            std::string& err) {
  json::Object args;
  args["platform"] = platform;
  args["cookie"] = cookie;
  args["nickname"] = nickname;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("vip_save", args, res, err)) return false;
  parse_vips(res, out);
  return true;
}

bool MuzikoClient::delete_vip(const std::string& platform, std::vector<VIPStatus>& out,
                              std::string& err) {
  json::Object args;
  args["platform"] = platform;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("vip_delete", args, res, err)) return false;
  parse_vips(res, out);
  return true;
}

bool MuzikoClient::start_vip_qr(const std::string& platform, VIPQRStart& out, std::string& err) {
  json::Object args;
  args["platform"] = platform;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("vip_qr_start", args, res, err)) return false;
  out.id = res.str("id");
  std::string img = res.str("image");
  auto comma = img.find(',');
  out.image_b64 = (comma != std::string::npos) ? img.substr(comma + 1) : img;
  return !out.id.empty();
}

bool MuzikoClient::poll_vip_qr(const std::string& platform, const std::string& id,
                               VIPQRPoll& out, std::string& err) {
  json::Object args;
  args["platform"] = platform;
  args["id"] = id;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("vip_qr_poll", args, res, err)) return false;
  out.status = res.str("status", "wait");
  out.message = res.str("message");
  if (res.get("vips") != nullptr) {
    out.has_vips = true;
    parse_vips(res, out.vips);
  }
  return true;
}

bool MuzikoClient::transfer_export(const std::string& kind, TransferExportResult& out, std::string& err) {
  json::Object args;
  args["kind"] = kind;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("transfer_export", args, res, err)) return false;
  out.kind = res.str("kind", kind);
  out.json = res.str("json", "{}");
  out.tianshu = res.str("tianshu");
  out.filename = res.str("filename");
  out.empty = res.boolean("empty");
  return true;
}

bool MuzikoClient::transfer_import(const std::string& kind, const std::string& text,
                                   TransferImportResult& out, std::string& err, bool probe) {
  json::Object args;
  args["kind"] = kind;
  args["text"] = text;
  args["lang"] = default_lang_code();
  if (probe) args["probe"] = true;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("transfer_import", args, res, err)) return false;
  parse_transfer_import(res, kind, out);
  return true;
}

bool MuzikoClient::transfer_start(const std::string& kind, TransferStartResult& out, std::string& err) {
  json::Object args;
  args["kind"] = kind;
  args["lang"] = default_lang_code();
  json::Value res;
  if (!MuzikoBridge::instance().invoke("transfer_start", args, res, err)) return false;
  out.id = res.str("id");
  out.url = res.str("url");
  out.local_url = res.str("localUrl");
  out.has_lan = res.boolean("hasLan");
  std::string img = res.str("qrPng");
  auto comma = img.find(',');
  out.qr_b64 = (comma != std::string::npos) ? img.substr(comma + 1) : img;
  return !out.id.empty();
}

bool MuzikoClient::transfer_poll(const std::string& id, TransferPollResult& out, std::string& err) {
  json::Object args;
  args["id"] = id;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("transfer_poll", args, res, err)) return false;
  out.status = res.str("status", "waiting");
  out.received = res.boolean("received");
  parse_transfer_import(res, "", out);
  return true;
}

std::vector<bool> MuzikoClient::check_downloaded(const std::vector<TrackItem>& tracks, const std::string& dir) {
  std::vector<bool> out(tracks.size(), false);
  if (tracks.empty()) return out;
  const std::string lang = default_lang_code();
  json::Array items;
  items.reserve(tracks.size());
  for (const auto& t : tracks) {
    json::Object o;
    o["kind"] = t.kind; o["source"] = t.source; o["rid"] = t.rid;
    o["url"] = t.direct_url.empty() ? t.url : t.direct_url;
    if (!dir.empty()) o["dir"] = dir;
    o["lang"] = lang;
    o["title"] = t.title; o["artist"] = t.artist.empty() ? t.feed_name : t.artist;
    items.push_back(std::move(o));
  }
  json::Object args;
  args["items"] = std::move(items);
  json::Value res;
  std::string err;
  if (!MuzikoBridge::instance().invoke("download_check", args, res, err)) return out;
  if (auto* ex = res.get("exists")) {
    if (auto* arr = ex->as_array(); arr && arr->size() == tracks.size()) {
      for (size_t i = 0; i < tracks.size(); ++i) out[i] = (*arr)[i].as_bool();
    }
  }
  return out;
}

bool MuzikoClient::download_track(const TrackItem& track, AudioQuality quality,
                                  std::string& saved_path_out, std::string& err, const std::string& dir) {
  json::Object args;
  args["kind"] = track.kind;
  args["source"] = track.source;
  args["rid"] = track.rid;
  args["url"] = track.direct_url.empty() ? track.url : track.direct_url;
  if (!dir.empty()) args["dir"] = dir;
  args["lang"] = default_lang_code();
  args["quality"] = quality_to_raw(quality);
  args["title"] = track.title;
  args["artist"] = track.artist.empty() ? track.feed_name : track.artist;
  args["album"] = track.album;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("download", args, res, err)) return false;
  saved_path_out = res.str("file");
  return true;
}

bool MuzikoClient::rescan(std::string& err) {
  json::Value res;
  return MuzikoBridge::instance().invoke("rescan", json::Object{}, res, err);
}

bool MuzikoClient::delete_local_track(const std::string& file, std::string& err) {
  json::Object args;
  args["file"] = file;
  json::Value res;
  return MuzikoBridge::instance().invoke("library_delete", args, res, err);
}

bool MuzikoClient::manage_sources(const SourcesRequest& req,
                                  SourcesResult& out, std::string& err) {
  json::Object args;
  args["lang"] = default_lang_code();
  if (!req.raw.empty()) args["raw"] = req.raw;
  if (!req.toggle.empty()) args["toggle"] = req.toggle;
  if (!req.del.empty()) args["del"] = req.del;
  if (!req.move.empty()) args["move"] = req.move;
  if (req.use_default) args["default"] = true;
  if (req.preview) args["preview"] = true;
  json::Value res;
  if (!MuzikoBridge::instance().invoke("sources", args, res, err)) return false;
  out = SourcesResult{};
  if (auto* arr = res.get("rows"); arr && arr->is_array()) {
    for (const auto& it : *arr->as_array()) {
      out.rows.push_back({it.str("id"), it.str("label"), it.boolean("on", false)});
    }
  }
  out.json = res.str("json", "{}");
  out.tianshu = res.str("tianshu");
  if (auto* h = res.get("health")) {
    out.has_health = true;
    parse_health_summary(res, out.health);
    out.health_message = h->str("message");
    out.health_focus = h->str("focus");
    if (auto* v = h->get("vips"); v && v->is_array()) {
      out.has_health_vips = true;
      parse_vips(*h, out.health_vips);
    }
  }
  return true;
}

}  // namespace muziko
