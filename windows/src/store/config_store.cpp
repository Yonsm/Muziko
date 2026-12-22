#include "store/config_store.hpp"
#include "core/json.hpp"
#include "core/muziko_bridge.hpp"

#include <shlobj.h>
#include <windows.h>

#include <filesystem>
#include <fstream>
#include <initializer_list>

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
  std::string s((std::istreambuf_iterator<char>(ifs)), std::istreambuf_iterator<char>());
  if (s.size() >= 3 && static_cast<unsigned char>(s[0]) == 0xEF &&
      static_cast<unsigned char>(s[1]) == 0xBB && static_cast<unsigned char>(s[2]) == 0xBF) {
    s.erase(0, 3);
  }
  return s;
}

std::filesystem::path known_dir(REFKNOWNFOLDERID id) {
  PWSTR raw = nullptr;
  if (FAILED(SHGetKnownFolderPath(id, 0, nullptr, &raw)) || !raw) return {};
  std::filesystem::path p(raw);
  CoTaskMemFree(raw);
  return p;
}

std::filesystem::path exe_dir() {
  wchar_t buf[4096]{};
  DWORD n = GetModuleFileNameW(nullptr, buf, 4096);
  return n > 0 && n < 4096 ? std::filesystem::path(buf).parent_path() : std::filesystem::path{};
}

std::filesystem::path resolve_dir(const wchar_t* name, std::initializer_list<std::filesystem::path> bases,
                                  const std::filesystem::path& fallback) {
  std::error_code ec;
  for (const auto& b : bases) {
    if (!b.empty() && std::filesystem::is_directory(b / name, ec)) return b / name;
  }
  std::filesystem::create_directories(fallback, ec);
  return fallback;
}

}  // namespace

std::wstring ConfigStore::app_data_dir() {
  static const std::wstring dir = [] {
    std::error_code ec;
    auto exe = exe_dir(), cfg = known_dir(FOLDERID_RoamingAppData);
    if (!exe.empty() && std::filesystem::is_regular_file(exe / L"muziko.json", ec)) return exe.wstring();
    auto target = !cfg.empty() ? cfg / L"Muziko" : (!exe.empty() ? exe : std::filesystem::path(L"."));
    std::filesystem::create_directories(target, ec);
    return target.wstring();
  }();
  return dir;
}

std::string ConfigStore::default_music_dir() {
  auto data = std::filesystem::path(app_data_dir()), music = known_dir(FOLDERID_Music);
  auto fb = music.empty() ? data / L"Music" : music;
  return wide_to_utf8(resolve_dir(L"Music", {exe_dir(), data}, fb).wstring());
}

void ConfigStore::wipe_app_data() {
  std::error_code ec;
  std::filesystem::path dir(app_data_dir()), exe = exe_dir();
  if (dir.empty()) return;
  for (const wchar_t* name : {L"muziko.json", L"muziko.cfg", L"muziko.vip", L"muziko.src", L"muziko.cache", L"muziko.remote"}) {
    std::filesystem::remove(dir / name, ec);
  }
  for (auto it = std::filesystem::directory_iterator(dir, ec); !ec && it != std::filesystem::directory_iterator(); it.increment(ec)) {
    if (!it->is_regular_file(ec)) continue;
    std::wstring fn = it->path().filename().wstring();
    if (fn.ends_with(L".muziko.json") || fn.starts_with(L"muziko.json.corrupt.")) {
      std::filesystem::remove(it->path(), ec);
    }
  }
  std::filesystem::remove_all(dir / L"muziko.cover", ec);
  if (exe.empty() || !std::filesystem::equivalent(dir, exe, ec)) {
    std::filesystem::remove(dir, ec);  // 非便携目录仅当已空时移除（保留 Music 等用户文件）
  }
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
  cfg.tab_order = val.str("tabOrder");
  return cfg;
}

bool ConfigStore::save(const AppConfig& cfg) {
  json::Object obj;
  if (!cfg.music_dir.empty() && cfg.music_dir != default_music_dir()) obj["musicDir"] = cfg.music_dir;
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
  if (!cfg.tab_order.empty()) obj["tabOrder"] = cfg.tab_order;
  std::filesystem::path p = std::filesystem::path(app_data_dir()) / L"muziko.cfg";
  return atomic_write_text(p, json::dump(json::Value(std::move(obj))));
}

}  // namespace muziko
