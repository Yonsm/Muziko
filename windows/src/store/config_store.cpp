#include "store/config_store.hpp"
#include "core/json.hpp"
#include "core/muziko_bridge.hpp"

#include <shlobj.h>
#include <windows.h>

#include <filesystem>
#include <fstream>

namespace muziko {

namespace {

bool atomic_write_text(const std::filesystem::path& target, const std::string& content) {
  std::error_code ec;
  std::filesystem::create_directories(target.parent_path(), ec);
  std::filesystem::path tmp = target;
  tmp += L".tmp";
  {
    std::ofstream ofs(tmp, std::ios::binary | std::ios::trunc);
    if (!ofs.is_open()) return false;
    ofs.write(content.data(), static_cast<std::streamsize>(content.size()));
    ofs.flush();
    if (!ofs.good()) return false;
  }
  return MoveFileExW(tmp.c_str(), target.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
}

std::string read_text(const std::filesystem::path& path) {
  std::ifstream ifs(path, std::ios::binary);
  if (!ifs.is_open()) return {};
  return std::string(std::istreambuf_iterator<char>(ifs), std::istreambuf_iterator<char>());
}

}  // namespace

namespace {

std::wstring g_data_dir_override;

}  // namespace

void ConfigStore::set_data_dir_override(const std::wstring& dir) {
  g_data_dir_override = dir;
}

std::wstring ConfigStore::app_data_dir() {
  if (!g_data_dir_override.empty()) {
    std::filesystem::path dir(g_data_dir_override);
    std::error_code ec;
    std::filesystem::create_directories(dir, ec);
    return dir.wstring();
  }
  PWSTR raw = nullptr;
  std::wstring base;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &raw)) && raw) {
    base = raw;
    CoTaskMemFree(raw);
  } else {
    base = L".";
  }
  std::filesystem::path dir = std::filesystem::path(base) / L"Muziko";
  std::error_code ec;
  std::filesystem::create_directories(dir, ec);
  return dir.wstring();
}

std::string ConfigStore::default_music_dir() {
  PWSTR raw = nullptr;
  std::wstring music;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Music, 0, nullptr, &raw)) && raw) {
    music = raw;
    CoTaskMemFree(raw);
  }
  if (!music.empty()) {
    std::error_code ec;
    if (std::filesystem::exists(music, ec)) return wide_to_utf8(music);
  }
  std::filesystem::path fallback = std::filesystem::path(app_data_dir()) / L"Music";
  std::error_code ec;
  std::filesystem::create_directories(fallback, ec);
  return wide_to_utf8(fallback.wstring());
}

AppConfig ConfigStore::load() {
  AppConfig cfg;
  cfg.music_dir = default_music_dir();
  std::filesystem::path p = std::filesystem::path(app_data_dir()) / L"muziko.cfg";
  std::string raw = read_text(p);
  if (raw.empty()) return cfg;

  json::Value val;
  if (!json::parse(raw, val) || !val.is_object()) return cfg;

  std::string md = val.str("musicDir");
  if (!md.empty()) cfg.music_dir = md;
  cfg.minimize_to_tray = val.boolean("minimizeToTray", true);
  if (val.get("closeBehavior")) {
    cfg.close_behavior = close_behavior_from_raw(val.str("closeBehavior"), cfg.minimize_to_tray);
    cfg.minimize_to_tray = (cfg.close_behavior != CloseBehavior::Exit);
  } else {
    cfg.close_behavior = cfg.minimize_to_tray ? CloseBehavior::Smart : CloseBehavior::Exit;
  }
  int w = val.integer("windowW", cfg.window_w), h = val.integer("windowH", cfg.window_h);
  if (w >= 360 && w <= 8192) cfg.window_w = w;
  if (h >= 480 && h <= 4320) cfg.window_h = h;
  if (val.get("windowX") && val.get("windowY")) { cfg.window_x = val.integer("windowX", 0); cfg.window_y = val.integer("windowY", 0); }
  cfg.window_max = val.boolean("windowMax", false);
  cfg.last_update_check_at = val.int64("lastUpdateCheckAt", 0);
  return cfg;
}

bool ConfigStore::save(const AppConfig& cfg) {
  json::Object obj;
  obj["musicDir"] = cfg.music_dir;
  obj["minimizeToTray"] = cfg.minimize_to_tray;
  obj["closeBehavior"] = close_behavior_to_raw(cfg.close_behavior);
  if (cfg.window_x != INT_MIN) {
    obj["windowX"] = cfg.window_x;
    obj["windowY"] = cfg.window_y;
    obj["windowW"] = cfg.window_w;
    obj["windowH"] = cfg.window_h;
  }
  if (cfg.window_max) obj["windowMax"] = true;
  if (cfg.last_update_check_at > 0) obj["lastUpdateCheckAt"] = cfg.last_update_check_at;
  std::filesystem::path p = std::filesystem::path(app_data_dir()) / L"muziko.cfg";
  return atomic_write_text(p, json::dump(json::Value(std::move(obj))));
}

}  // namespace muziko
