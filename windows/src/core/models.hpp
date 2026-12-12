#pragma once

#include "core/json.hpp"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

namespace muziko {

enum class AudioQuality { Standard, High, Lossless };

inline std::string quality_to_raw(AudioQuality q) {
  switch (q) {
    case AudioQuality::Standard: return "128k";
    case AudioQuality::Lossless: return "lossless";
    default: return "320k";
  }
}

inline std::string quality_label(AudioQuality q) {
  switch (q) {
    case AudioQuality::Standard: return "标准";
    case AudioQuality::Lossless: return "无损";
    default: return "极高";
  }
}

inline AudioQuality quality_from_raw(const std::string& raw) {
  if (raw == "128k") return AudioQuality::Standard;
  if (raw == "lossless") return AudioQuality::Lossless;
  return AudioQuality::High;
}

enum class PlayMode { List, Single, Shuffle, Order };

inline std::string play_mode_to_raw(PlayMode m) {
  switch (m) {
    case PlayMode::Single: return "single";
    case PlayMode::Shuffle: return "shuffle";
    case PlayMode::Order: return "order";
    default: return "list";
  }
}

inline std::string play_mode_label(PlayMode m) {
  switch (m) {
    case PlayMode::Single: return "单曲循环";
    case PlayMode::Shuffle: return "随机播放";
    case PlayMode::Order: return "顺序播放";
    default: return "列表循环";
  }
}

inline PlayMode play_mode_next(PlayMode m) {
  switch (m) {
    case PlayMode::List: return PlayMode::Single;
    case PlayMode::Single: return PlayMode::Shuffle;
    case PlayMode::Shuffle: return PlayMode::Order;
    default: return PlayMode::List;
  }
}

inline PlayMode play_mode_from_raw(const std::string& raw) {
  if (raw == "single") return PlayMode::Single;
  if (raw == "shuffle") return PlayMode::Shuffle;
  if (raw == "order") return PlayMode::Order;
  return PlayMode::List;
}

inline std::mutex& global_source_names_mutex() { static std::mutex mu; return mu; }
inline std::map<std::string, std::string>& global_source_names() {
  static std::map<std::string, std::string> names;
  return names;
}

inline std::string lookup_source_name(const std::string& code, const std::string& kind = "") {
  if (code.empty()) return "";
  std::lock_guard<std::mutex> lk(global_source_names_mutex());
  const auto& m = global_source_names();
  if (!kind.empty()) {
    if (auto it = m.find(kind + ":" + code); it != m.end() && !it->second.empty()) return it->second;
  }
  if (auto it = m.find(code); it != m.end() && !it->second.empty()) return it->second;
  return code;
}

inline std::string provider_short_name(const std::string& code) {
  return code.empty() ? "在线" : lookup_source_name(code);
}

inline std::string format_speed_label(double spd) {
  char buf[24];
  std::snprintf(buf, sizeof(buf), (std::fabs(spd - std::round(spd)) < 0.01) ? "%.1fx" : "%.3gx", spd);
  return buf;
}

/// 同源 URL 只保留路径：去掉 http(s)://127.0.0.1|localhost|::1[:port] 前缀，
/// 与 Web / Android / Linux 的相对路径规则一致。
inline std::string strip_loopback_origin(const std::string& raw) {
  if (raw.empty()) return "";
  size_t scheme_end = raw.find("://");
  if (scheme_end == std::string::npos) return raw;
  std::string scheme;
  for (size_t i = 0; i < scheme_end; ++i) {
    scheme.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(raw[i]))));
  }
  if (scheme != "http" && scheme != "https") return raw;

  size_t host_start = scheme_end + 3;
  size_t host_end = raw.find_first_of("/?#", host_start);
  if (host_end == std::string::npos) host_end = raw.size();
  std::string host = raw.substr(host_start, host_end - host_start);
  size_t userinfo = host.rfind('@');
  if (userinfo != std::string::npos) host = host.substr(userinfo + 1);
  std::string hostname = host;
  if (!hostname.empty() && hostname.front() == '[') {
    size_t close = hostname.find(']');
    if (close != std::string::npos) hostname = hostname.substr(1, close - 1);
  } else {
    size_t colon = hostname.find(':');
    if (colon != std::string::npos) hostname = hostname.substr(0, colon);
  }
  std::string lowered;
  for (char ch : hostname) {
    lowered.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(ch))));
  }
  if (lowered != "127.0.0.1" && lowered != "localhost" && lowered != "::1") return raw;
  if (host_end >= raw.size()) return "/";
  if (raw[host_end] != '/') return "/" + raw.substr(host_end);
  return raw.substr(host_end);
}

inline bool is_local_cover_uri(const std::string& raw) {
  std::string s = strip_loopback_origin(raw);
  return s.rfind("/api/library/pic?", 0) == 0;
}

inline std::string strip_sensitive_query(const std::string& raw) {
  if (raw.empty()) return "";
  auto q = raw.find('?');
  if (q == std::string::npos) return raw;
  std::string base = raw.substr(0, q);
  std::string query = raw.substr(q + 1);
  std::vector<std::string> kept;
  std::stringstream ss(query);
  std::string pair;
  while (std::getline(ss, pair, '&')) {
    if (pair.empty()) continue;
    auto eq = pair.find('=');
    std::string k = (eq == std::string::npos) ? pair : pair.substr(0, eq);
    for (char& ch : k) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    if (k == "token" || k == "access_token" || k == "authorization" ||
        k == "cookie" || k == "password") {
      continue;
    }
    kept.push_back(pair);
  }
  if (kept.empty()) return base;
  std::string out = base + "?";
  for (size_t i = 0; i < kept.size(); ++i) {
    if (i > 0) out.push_back('&');
    out += kept[i];
  }
  return out;
}

struct TrackItem {
  std::string key;
  std::string kind = "online";  // library | online | podcast | radio
  std::string title;
  std::string artist;
  std::string album;
  std::string dir;
  std::string duration;
  std::string source;
  std::string rid;
  std::string pic;
  bool has_cover = true;
  std::string url;
  std::string direct_url;
  std::string category;
  std::string vip_tag;
  bool vip_playable = false;
  std::string pub_date;
  int64_t saved_at = 0;
  std::string raw_url;
  std::string codec;
  int bitrate = 0;
  std::string country;
  std::string tags;

  std::string canonical_key() const {
    if (!key.empty()) return key;
    if (!source.empty() && !rid.empty()) return source + ":" + rid;
    return kind + ":" + url;
  }

  bool is_downloadable() const {
    return kind == "online" && !source.empty() && !rid.empty();
  }

  std::string local_file() const {
    return !rid.empty() ? rid : (key.rfind("library:", 0) == 0 ? key.substr(8) : "");
  }

  bool is_ape() const {
    auto check = [](const std::string& s) {
      if (s.size() < 4) return false;
      std::string tail = s.substr(s.size() - 4);
      for (char& ch : tail) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
      return tail == ".ape";
    };
    return kind == "library" && (check(rid) || check(url) || check(title));
  }

  static std::string region_badge_name(const std::string& code, bool is_radio) {
    std::string up;
    for (char ch : code) up.push_back(static_cast<char>(std::toupper(static_cast<unsigned char>(ch))));
    if (is_radio && up.empty()) return "全球";
    static constexpr const char* kMap[][2] = {
        {"CN", "中国"}, {"US", "美国"}, {"GB", "英国"}, {"JP", "日本"}, {"KR", "韩国"},
        {"DE", "德国"}, {"FR", "法国"}, {"SG", "新加坡"}, {"CA", "加拿大"}, {"AU", "澳大利亚"},
        {"HK", "中国香港"}, {"MO", "中国澳门"}, {"TW", "中国台湾"}};
    for (const auto& kv : kMap) if (up == kv[0]) return kv[1];
    return up.empty() ? "CN" : up;
  }

  std::string source_badge() const {
    if (kind == "radio") return source.empty() ? "电台" : lookup_source_name(source, "radio");
    if (kind == "podcast") return source.empty() ? "播客" : lookup_source_name(source, "podcast");
    if (kind == "library") return "曲库";
    return provider_short_name(source);
  }

  std::string subtitle() const {
    std::vector<std::string> parts;
    if (kind == "radio") {
      parts.push_back(category.empty() ? "综合" : category);
      if (!codec.empty() || bitrate > 0) {
        std::string fmt = (!codec.empty() && bitrate > 0)
                              ? (codec + " " + std::to_string(bitrate) + "k")
                              : (!codec.empty() ? codec : (std::to_string(bitrate) + "k"));
        parts.push_back(std::move(fmt));
      }
      if (!country.empty()) parts.push_back(country);
      if (!tags.empty()) parts.push_back(tags);
      parts.push_back("实时直播流");
    } else if (kind == "podcast") {
      if (!artist.empty()) parts.push_back(artist);
      if (!pub_date.empty()) parts.push_back(pub_date);
      if (!duration.empty()) parts.push_back(duration);
    } else if (kind == "library") {
      if (!artist.empty()) parts.push_back(artist);
      if (!album.empty()) parts.push_back(album);
      else if (parts.empty() && !dir.empty()) parts.push_back(dir);
    } else {
      if (!artist.empty()) parts.push_back(artist);
      if (!album.empty()) parts.push_back(album);
      if (!duration.empty()) parts.push_back(duration);
    }
    if (parts.empty()) {
      if (kind == "podcast") return "播客节目";
      if (kind == "library") return "曲库";
      return "音乐";
    }
    std::string out;
    for (size_t i = 0; i < parts.size(); ++i) {
      if (i > 0) out += " · ";
      out += parts[i];
    }
    return out;
  }

  json::Value to_json(bool sanitize_urls = false) const {
    auto stored_url = [sanitize_urls](const std::string& value) {
      return strip_loopback_origin(sanitize_urls ? strip_sensitive_query(value) : value);
    };
    json::Object obj;
    obj["key"] = canonical_key();
    obj["kind"] = kind;
    obj["title"] = title;
    obj["artist"] = artist;
    obj["album"] = album;
    obj["dir"] = dir;
    obj["duration"] = duration;
    obj["source"] = source;
    obj["rid"] = rid;
    obj["pic"] = stored_url(pic);
    obj["url"] = stored_url(url);
    obj["directUrl"] = stored_url(direct_url);
    obj["category"] = category;
    obj["vipTag"] = vip_tag;
    obj["vipPlayable"] = vip_playable;
    obj["pubDate"] = pub_date;
    if (saved_at > 0) obj["savedAt"] = saved_at;
    if (!raw_url.empty()) obj["rawUrl"] = stored_url(raw_url);
    if (!codec.empty()) obj["codec"] = codec;
    if (bitrate > 0) obj["bitrate"] = bitrate;
    if (!country.empty()) obj["country"] = country;
    if (!tags.empty()) obj["tags"] = tags;
    return json::Value(std::move(obj));
  }

  static bool from_json(const json::Value& v, TrackItem& out,
                        const std::string& default_kind = "online") {
    if (!v.is_object()) return false;
    std::string t = v.str("title");
    if (t.empty()) t = v.str("name");
    if (t.empty()) return false;
    out = TrackItem{};
    out.kind = v.str("kind", default_kind);
    out.title = std::move(t);
    out.artist = v.str("artist");
    out.album = v.str("album");
    out.dir = v.str("dir");
    out.duration = v.str("duration");
    out.source = v.str("source");
    out.rid = v.str("rid");
    out.url = v.str("url");
    if (out.rid.empty() && out.url.empty()) {
      // 本地曲库回传相对曲库根的纯相对路径；持久化用同源媒体路径（/m/<相对路径>）。
      std::string file = v.str("file");
      if (file.rfind("/m/", 0) == 0) file.erase(0, 3);
      if (!file.empty()) {
        out.rid = file;
        out.url = "/m/" + file;
        if (out.dir.empty()) {
          auto slash = file.rfind('/');
          if (slash != std::string::npos) out.dir = file.substr(0, slash);
        }
      }
    }
    if (v.get("file") != nullptr || v.get("hasCover") != nullptr) {
      out.has_cover = v.boolean("hasCover", false);
    }
    out.pic = v.str("pic");
    if (out.pic.empty() && out.kind == "library" && out.has_cover && !out.rid.empty()) {
      out.pic = "/api/library/pic?file=" + out.rid;
    }
    if (out.url.empty()) out.url = v.str("audioUrl");
    out.direct_url = v.str("directUrl");
    if (out.url.empty()) out.url = out.direct_url;
    if (out.direct_url.empty() && (out.kind == "radio" || out.kind == "podcast")) out.direct_url = out.url;
    out.category = v.str("category");
    out.vip_tag = v.str("vipTag");
    out.vip_playable = v.boolean("vipPlayable", false);
    out.pub_date = v.str("pubDate");
    out.saved_at = v.int64("savedAt");
    out.raw_url = v.str("rawUrl");
    out.codec = v.str("codec");
    out.bitrate = v.integer("bitrate", 0);
    out.country = v.str("country");
    out.tags = v.str("tags");
    std::string raw_key = v.str("key");
    if (!raw_key.empty()) {
      out.key = std::move(raw_key);
    } else if (out.kind == "library" && out.source.empty() && !out.rid.empty()) {
      out.key = "library:" + out.rid;
    } else {
      out.key = out.canonical_key();
    }
    return true;
  }
};

struct PodcastFeed {
  std::string id;
  std::string name;
  std::string category = "播客";
  std::string url;
  std::string pic;
  std::string source;

  static bool from_json(const json::Value& v, PodcastFeed& out) {
    if (!v.is_object()) return false;
    std::string name = v.str("name");
    std::string url = v.str("url");
    std::string id = v.str("id");
    if (id.empty()) id = url;
    if (name.empty() || id.empty()) return false;
    out = PodcastFeed{};
    out.id = std::move(id);
    out.name = std::move(name);
    out.category = v.str("category", "播客");
    out.url = std::move(url);
    out.pic = v.str("pic");
    out.source = v.str("source");
    return true;
  }
};

struct CountryOption {
  std::string id;
  std::string name;
};

struct PodcastBoard {
  std::string id;
  std::string name;
};

struct PodcastBoardsResult {
  std::vector<PodcastBoard> boards;
  std::vector<PodcastFeed> feeds;
};

struct RadioBoard {
  std::string id;
  std::string name;
};

struct RadioBoardsResult {
  std::vector<RadioBoard> boards;
  std::vector<TrackItem> stations;
  std::vector<CountryOption> countries;
};

struct PodcastResolveResult {
  std::string mode = "search";
  std::vector<PodcastFeed> list;
  PodcastFeed feed;
  bool has_feed = false;
  std::vector<TrackItem> episodes;
};

struct RadioResolveResult {
  std::string mode = "search";
  std::vector<TrackItem> list;
};

struct BoardInfo {
  std::string id;
  std::string name;
  std::string source;
};

struct BoardsResult {
  std::vector<BoardInfo> boards;
  std::string first_board_id;
  std::vector<TrackItem> tracks;
  bool has_more = false;
};

struct PlaylistInfo {
  std::string id;
  std::string name;
  int64_t updated_at = 0;
  std::vector<TrackItem> items;
};

struct VIPStatus {
  std::string platform;
  std::string name;
  bool logged_in = false;
  std::string nickname;
  std::string vip_label;
  std::string token_state = "none";
  std::string token_reason;
};

struct SourceMeta {
  std::string id;
  std::string kind;
  std::string name;
  std::string short_name;
  bool region = false;
  std::vector<std::string> regions;
  bool remote = false;
  std::string login_mode = "none";
  std::string login_url;
  bool supports_qr = false;
  std::string manual_hint;

  bool supports_vip() const { return kind.empty() && !login_mode.empty() && login_mode != "none"; }
};

struct VIPQRStart {
  std::string id;
  std::string image_b64;
};

struct VIPQRPoll {
  std::string status = "wait";
  std::string message;
  bool has_vips = false;
  std::vector<VIPStatus> vips;
};

struct ServiceSummary {
  std::string version;
  std::string build_time;
  std::string go_version;
  std::string profile;
  int64_t uptime_sec = 0;
  int library_count = 0;
  int podcast_count = 0;
  int radio_count = 0;
  bool library_scanning = false;
  std::string library_status = "ready";
  std::string root_dir;
  std::string remote_url;
  std::string remote_web_url;
  std::string remote_user;
  std::string remote_error;
  std::vector<std::string> sources;
  std::vector<std::string> online_sources;
  std::vector<SourceMeta> source_meta;
  std::vector<std::string> podcast_sources;
  std::vector<std::string> radio_sources;

  bool is_remote() const { return !remote_url.empty(); }
  bool can_write_library() const { return library_status != "disabled" && remote_user.empty(); }

  bool has_source_tab(const std::string& tab) const {
    for (const auto& s : sources) if (s == tab) return true;
    return false;
  }

  const SourceMeta* find_source_meta(const std::string& id, const std::string& kind = "") const {
    for (const auto& m : source_meta) {
      if (m.kind == kind && m.id == id) return &m;
    }
    return nullptr;
  }

  bool feed_is_remote(const std::string& kind, const std::string& id) const {
    if (const auto* m = find_source_meta(id, kind)) return m->remote;
    return false;
  }

  std::string feed_region_id(const std::string& kind) const {
    for (const auto& m : source_meta) {
      if (m.kind == kind && m.region) return m.id;
    }
    return "";
  }

  std::vector<std::string> feed_regions(const std::string& kind, const std::string& id = "") const {
    std::string target = id.empty() ? feed_region_id(kind) : id;
    if (!target.empty()) {
      if (const auto* m = find_source_meta(target, kind)) return m->regions;
    }
    return {};
  }

  std::vector<SourceMeta> vip_sources() const {
    std::vector<SourceMeta> out;
    for (const auto& m : source_meta) if (m.supports_vip()) out.push_back(m);
    return out;
  }

  std::string source_short_name(const std::string& id) const {
    if (const auto* m = find_source_meta(id); m && !m->short_name.empty()) return m->short_name;
    return provider_short_name(id);
  }

  std::string podcast_source_label(const std::string& id) const {
    if (const auto* m = find_source_meta(id, "podcast"); m && !m->short_name.empty()) return m->short_name;
    return provider_short_name(id);
  }

  std::string radio_source_label(const std::string& id) const {
    if (const auto* m = find_source_meta(id, "radio"); m && !m->short_name.empty()) return m->short_name;
    return provider_short_name(id);
  }
};

struct LocalLibraryPage {
  std::vector<TrackItem> tracks;
  int total = 0;
  bool scanning = false;
  std::vector<std::string> dirs;
  std::map<std::string, int> dir_counts;
  std::string root;
  bool has_health = false;
  ServiceSummary health;
};

struct LyricLine {
  double time_sec = 0.0;
  std::string text;
};

struct ProgressEntry {
  double position = 0.0;
  double duration = 0.0;
  bool played = false;
  int64_t updated_at = 0;
};

inline std::string format_time(double sec) {
  if (!std::isfinite(sec) || sec < 0.0) return "00:00";
  int total = static_cast<int>(std::floor(sec));
  int m = total / 60;
  int s = total % 60;
  char buf[16];
  std::snprintf(buf, sizeof(buf), "%02d:%02d", m, s);
  return buf;
}


}  // namespace muziko
