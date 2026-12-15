#include "store/user_store.hpp"

#include "core/muziko_bridge.hpp"
#include "store/config_store.hpp"

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace muziko {

namespace {

json::Value invoke_store(const std::string& op, const json::Object& args, bool& ok_out) {
  json::Value res;
  std::string err;
  ok_out = MuzikoBridge::instance().invoke(op, args, res, err);
  return res;
}

std::vector<TrackItem> parse_tracks(const json::Value* arr, size_t limit) {
  std::vector<TrackItem> out;
  const auto* list = arr ? arr->as_array() : nullptr;
  if (!list) return out;
  for (const auto& it : *list) {
    if (out.size() >= limit) break;
    TrackItem t;
    if (TrackItem::from_json(it, t) && (!t.title.empty() || !t.key.empty())) out.push_back(std::move(t));
  }
  return out;
}

json::Array tracks_to_json(const std::vector<TrackItem>& list, size_t limit) {
  json::Array arr;
  for (size_t i = 0; i < list.size() && i < limit; ++i) arr.push_back(list[i].to_json());
  return arr;
}

std::vector<std::string> parse_strings(const json::Value* arr, size_t limit) {
  std::vector<std::string> out;
  const auto* list = arr ? arr->as_array() : nullptr;
  if (!list) return out;
  for (const auto& it : *list) {
    if (out.size() >= limit) break;
    if (it.is_string() && !it.as_string().empty()) out.push_back(it.as_string());
  }
  return out;
}

std::string lower_ascii(std::string s) {
  for (char& c : s) if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
  return s;
}

std::string upper_ascii(std::string s) {
  for (char& c : s) if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
  return s;
}

}  // namespace

std::string UserStore::normalize_podcast_source(const std::string& raw) {
  return raw;
}

std::string UserStore::normalize_radio_source(const std::string& raw) {
  return raw;
}

void UserStore::load() {
  bool ok = false;
  json::Value root = invoke_store("store_get", {}, ok);
  if (ok) apply_snapshot(&root);
}

bool UserStore::save() const {
  json::Object kv;
  kv["theme"] = theme;
  kv["tab"] = tab;
  kv["volume"] = std::clamp(volume, 0.0, 1.0);
  kv["play_mode"] = play_mode_to_raw(play_mode);
  kv["speed_idx"] = std::clamp(speed_idx, 0, 3);
  kv["quality"] = quality_to_raw(quality);
  kv["online_source"] = online_source;
  kv["mine_tab"] = mine_tab;
  kv["podcast_source"] = normalize_podcast_source(podcast_source);
  kv["radio_source"] = normalize_radio_source(radio_source);
  kv["podcast_country"] = podcast_country.empty() ? "cn" : lower_ascii(podcast_country);
  kv["radio_country"] = upper_ascii(radio_country);
  kv["sort"] = sort;
  kv["proxy"] = force_proxy ? json::Value("1") : json::Value(nullptr);
  kv["ignoredUpdateVersion"] = ignored_update_version.empty() ? json::Value(nullptr) : json::Value(ignored_update_version);
  kv["autoCheckUpdate"] = auto_check_update;
  bool ok = false;
  invoke_store("store_set", kv, ok);
  return ok;
}

bool UserStore::save_queue() const {
  json::Object qargs;
  qargs["action"] = "save_queue";
  qargs["queue"] = tracks_to_json(queue, kMaxQueue);
  qargs["index"] = queue_index;
  qargs["time"] = queue_time;
  bool qok = false;
  invoke_store("store_mutate", qargs, qok);
  return qok;
}

void UserStore::record_search(const std::string& q) {
  json::Object args{{"action", "record_search"}, {"key", "search_hist"}, {"query", q}};
  bool ok = false;
  json::Value res = invoke_store("store_mutate", args, ok);
  if (ok) search_history = parse_strings(res.get("list"), kMaxSearchHistory);
}

void UserStore::remove_search_history_item(const std::string& q) {
  auto it = std::remove(search_history.begin(), search_history.end(), q);
  if (it == search_history.end()) return;
  search_history.erase(it, search_history.end());
  json::Array arr;
  for (const auto& s : search_history) arr.push_back(s);
  bool ok = false;
  invoke_store("store_set", {{"search_hist", arr.empty() ? json::Value(nullptr) : json::Value(std::move(arr))}}, ok);
}

void UserStore::clear_search_history() {
  bool ok = false;
  invoke_store("store_mutate", {{"action", "clear_search"}, {"key", "search_hist"}}, ok);
  search_history.clear();
}

void UserStore::record_podcast_search(const std::string& q) {
  json::Object args{{"action", "record_search"}, {"key", "podcast_hist"}, {"query", q}};
  bool ok = false;
  json::Value res = invoke_store("store_mutate", args, ok);
  if (ok) podcast_history = parse_strings(res.get("list"), kMaxSearchHistory);
}

void UserStore::remove_podcast_history_item(const std::string& q) {
  auto it = std::remove(podcast_history.begin(), podcast_history.end(), q);
  if (it == podcast_history.end()) return;
  podcast_history.erase(it, podcast_history.end());
  json::Array arr;
  for (const auto& s : podcast_history) arr.push_back(s);
  bool ok = false;
  invoke_store("store_set", {{"podcast_hist", arr.empty() ? json::Value(nullptr) : json::Value(std::move(arr))}}, ok);
}

void UserStore::clear_podcast_history() {
  bool ok = false;
  invoke_store("store_mutate", {{"action", "clear_search"}, {"key", "podcast_hist"}}, ok);
  podcast_history.clear();
}

void UserStore::record_radio_search(const std::string& q) {
  json::Object args{{"action", "record_search"}, {"key", "radio_hist"}, {"query", q}};
  bool ok = false;
  json::Value res = invoke_store("store_mutate", args, ok);
  if (ok) radio_history = parse_strings(res.get("list"), kMaxSearchHistory);
}

void UserStore::remove_radio_history_item(const std::string& q) {
  auto it = std::remove(radio_history.begin(), radio_history.end(), q);
  if (it == radio_history.end()) return;
  radio_history.erase(it, radio_history.end());
  json::Array arr;
  for (const auto& s : radio_history) arr.push_back(s);
  bool ok = false;
  invoke_store("store_set", {{"radio_hist", arr.empty() ? json::Value(nullptr) : json::Value(std::move(arr))}}, ok);
}

void UserStore::clear_radio_history() {
  bool ok = false;
  invoke_store("store_mutate", {{"action", "clear_search"}, {"key", "radio_hist"}}, ok);
  radio_history.clear();
}

bool UserStore::is_favorite(const std::string& key) const {
  return std::any_of(favorites.begin(), favorites.end(), [&](const TrackItem& t) { return t.canonical_key() == key; }) ||
         std::any_of(podcast_fav_episodes.begin(), podcast_fav_episodes.end(), [&](const TrackItem& t) { return t.canonical_key() == key; });
}

bool UserStore::toggle_favorite(const TrackItem& track) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "toggle_fav"}, {"item", track.to_json()}}, ok);
  if (ok) apply_from_root(res);
  return ok && res.boolean("added");
}

void UserStore::record_history(const TrackItem& track) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "record_hist"}, {"item", track.to_json()}}, ok);
  if (ok) history = parse_tracks(res.get("history"), kMaxHistory);
}

void UserStore::clear_history() {
  bool ok = false;
  invoke_store("store_set", {{"history", json::Value(nullptr)}}, ok);
  history.clear();
}

void UserStore::save_progress(const std::string& key, double pos, double dur) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "save_progress"}, {"key", key}, {"position", pos}, {"duration", dur}}, ok);
  if (ok) {
    const auto* pm = res.get("progress") ? res.get("progress")->as_object() : nullptr;
    if (pm) {
      progress.clear();
      for (const auto& [k, v] : *pm) {
        ProgressEntry e;
        e.position = v.number("position");
        e.duration = v.number("duration");
        e.played = v.boolean("played");
        e.updated_at = v.int64("updatedAt");
        progress[k] = e;
      }
    }
  }
}

std::string UserStore::create_playlist(const std::string& name) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "create_playlist"}, {"name", name}}, ok);
  if (!ok) return {};
  apply_from_root(res);
  const json::Value* pl = res.get("playlist");
  return pl ? pl->str("id") : std::string{};
}

bool UserStore::rename_playlist(const std::string& id, const std::string& new_name) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "rename_playlist"}, {"id", id}, {"name", new_name}}, ok);
  if (ok) apply_from_root(res);
  return ok;
}

void UserStore::delete_playlist(const std::string& id) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "delete_playlist"}, {"id", id}}, ok);
  if (ok) apply_from_root(res);
}

void UserStore::add_to_playlist(const std::string& id, const TrackItem& track) {
  add_tracks_to_playlist(id, {track});
}

void UserStore::add_tracks_to_playlist(const std::string& id, const std::vector<TrackItem>& tracks) {
  if (tracks.empty()) return;
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "add_to_playlist"}, {"id", id}, {"items", tracks_to_json(tracks, tracks.size())}}, ok);
  if (ok) apply_from_root(res);
}

void UserStore::remove_from_playlist(const std::string& id, const std::string& track_key) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "remove_from_playlist"}, {"id", id}, {"key", track_key}}, ok);
  if (ok) apply_from_root(res);
}

bool UserStore::remove_track_references(const std::string& key) {
  if (key.empty()) return false;
  bool changed = false;

  if (std::any_of(favorites.begin(), favorites.end(),
                  [&](const TrackItem& t) { return t.canonical_key() == key; })) {
    remove_from_playlist("fav", key);
    changed = true;
  }

  std::vector<std::string> matched_pl_ids;
  for (const auto& pl : playlists) {
    if (std::any_of(pl.items.begin(), pl.items.end(),
                    [&](const TrackItem& t) { return t.canonical_key() == key; })) {
      matched_pl_ids.push_back(pl.id);
    }
  }
  for (const auto& pl_id : matched_pl_ids) {
    remove_from_playlist(pl_id, key);
    changed = true;
  }

  json::Object kv;
  size_t hist_before = history.size();
  history.erase(std::remove_if(history.begin(), history.end(),
                               [&](const TrackItem& t) { return t.canonical_key() == key; }),
                history.end());
  if (history.size() != hist_before) {
    kv["history"] = tracks_to_json(history, kMaxHistory);
    changed = true;
  }

  if (progress.erase(key) > 0) {
    json::Object pm;
    for (const auto& [k, e] : progress) {
      json::Object po;
      po["position"] = e.position;
      po["duration"] = e.duration;
      if (e.played) po["played"] = true;
      po["updatedAt"] = e.updated_at;
      pm[k] = std::move(po);
    }
    kv["progress"] = std::move(pm);
    changed = true;
  }

  if (!kv.empty()) {
    bool ok = false;
    invoke_store("store_set", kv, ok);
  }
  return changed;
}

void UserStore::add_podcast_sub(const PodcastFeed& feed) {
  if (!is_podcast_subscribed(feed.url)) toggle_podcast_sub(feed);
}

bool UserStore::is_podcast_subscribed(const std::string& url) const {
  return std::any_of(podcast_subs.begin(), podcast_subs.end(),
                     [&](const PodcastFeed& f) { return f.url == url; });
}

bool UserStore::toggle_podcast_sub(const PodcastFeed& feed) {
  json::Object item{{"url", feed.url}, {"title", feed.name}, {"rid", feed.id}, {"pic", feed.pic}, {"category", feed.category}};
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "toggle_podcast_sub"}, {"item", std::move(item)}}, ok);
  if (ok) apply_from_root(res);
  return ok && res.boolean("subscribed");
}

bool UserStore::is_radio_subscribed(const std::string& key, const std::string& url) const {
  return std::any_of(radio_subs.begin(), radio_subs.end(), [&](const TrackItem& r) {
    return r.canonical_key() == key || (!url.empty() && r.url == url);
  });
}

bool UserStore::toggle_radio_sub(const TrackItem& track) {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "toggle_radio_sub"}, {"item", track.to_json()}}, ok);
  if (ok) apply_from_root(res);
  return ok && res.boolean("subscribed");
}

bool UserStore::clear_all() {
  bool ok = false;
  json::Value res = invoke_store("store_mutate", {{"action", "clear_all"}}, ok);
  return ok && res.boolean("ok") && apply_snapshot(res.get("root"));
}

bool UserStore::reload_from_core() {
  bool ok = false;
  json::Value res = invoke_store("store_get", {}, ok);
  return ok && apply_snapshot(&res);
}

bool UserStore::apply_snapshot(const json::Value* root) {
  if (!root || !root->is_object()) return false;
  *this = UserStore{};
  apply_from_root(*root);
  return true;
}

void UserStore::apply_from_root(const json::Value& root) {
  if (const auto* pls = root.get("playlists") ? root.get("playlists")->as_array() : nullptr) {
    favorites.clear();
    podcast_subs.clear();
    podcast_fav_episodes.clear();
    radio_subs.clear();
    playlists.clear();
    for (const auto& po : *pls) {
      std::string id = po.str("id");
      std::string name = po.str("name");
      auto items = parse_tracks(po.get("items"), kMaxPlaylistItems);
      if (id == "fav") {
        favorites = std::move(items);
      } else if (id == "podcast") {
        for (const auto& it : items) {
          if (it.url.empty()) continue;
          if (it.kind == "podcast") { podcast_fav_episodes.push_back(it); continue; }
          PodcastFeed f;
          f.id = it.rid.empty() ? it.url : it.rid;
          f.name = it.title;
          f.url = it.url;
          f.pic = it.pic;
          f.category = it.category.empty() ? tr_u8("播客", "Podcast") : it.category;
          podcast_subs.push_back(std::move(f));
        }
      } else if (id == "radio") {
        radio_subs = std::move(items);
      } else if (!id.empty() && !name.empty()) {
        PlaylistInfo pl;
        pl.id = std::move(id);
        pl.name = std::move(name);
        pl.updated_at = po.int64("updatedAt");
        pl.items = std::move(items);
        playlists.push_back(std::move(pl));
      }
    }
  }
  if (root.get("history")) history = parse_tracks(root.get("history"), kMaxHistory);
  if (const auto* pm = root.get("progress") ? root.get("progress")->as_object() : nullptr) {
    progress.clear();
    for (const auto& [k, v] : *pm) {
      ProgressEntry e;
      e.position = v.number("position");
      e.duration = v.number("duration");
      e.played = v.boolean("played");
      e.updated_at = v.int64("updatedAt");
      progress[k] = e;
    }
  }
  if (const json::Value* q = root.get("queue"); q && q->is_object()) {
    queue = parse_tracks(q->get("queue"), kMaxQueue);
    queue_index = q->integer("index", -1);
    queue_time = std::max(0.0, q->number("time", 0.0));
  }
  if (root.get("search_hist")) search_history = parse_strings(root.get("search_hist"), kMaxSearchHistory);
  if (root.get("podcast_hist")) podcast_history = parse_strings(root.get("podcast_hist"), kMaxSearchHistory);
  if (root.get("radio_hist")) radio_history = parse_strings(root.get("radio_hist"), kMaxSearchHistory);
  if (root.get("theme")) theme = root.str("theme", "auto");
  if (root.get("tab")) tab = root.str("tab", "online");
  if (root.get("volume")) volume = std::clamp(root.number("volume", 0.85), 0.0, 1.0);
  if (root.get("play_mode")) play_mode = play_mode_from_raw(root.str("play_mode"));
  if (root.get("speed_idx")) speed_idx = std::clamp(root.integer("speed_idx", 0), 0, 3);
  if (root.get("quality")) quality = quality_from_raw(root.str("quality"));
  if (root.get("online_source")) online_source = root.str("online_source");
  if (root.get("mine_tab")) mine_tab = root.str("mine_tab", "fav");
  if (root.get("podcast_source")) podcast_source = normalize_podcast_source(root.str("podcast_source"));
  if (root.get("radio_source")) radio_source = normalize_radio_source(root.str("radio_source"));
  if (root.get("podcast_country")) podcast_country = root.str("podcast_country", "cn");
  if (root.get("radio_country")) radio_country = root.str("radio_country");
  if (root.get("sort")) { auto s = root.str("sort"); sort = (s == "title" || s == "title_desc" || s == "artist" || s == "artist_desc") ? s : ""; }
  if (root.get("proxy")) force_proxy = (root.str("proxy") == "1");
  if (root.get("ignoredUpdateVersion")) ignored_update_version = root.str("ignoredUpdateVersion");
  if (root.get("autoCheckUpdate")) auto_check_update = root.boolean("autoCheckUpdate", true);
}

}  // namespace muziko
