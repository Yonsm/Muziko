#pragma once

#include "ui/main_window.hpp"
#include "core/muziko_bridge.hpp"

#include <commctrl.h>

#include <algorithm>
#include <cstring>
#include <functional>
#include <string>
#include <unordered_set>
#include <vector>

namespace muziko {

inline constexpr UINT_PTR kTimerPlayback = 1;
inline constexpr UINT_PTR kTimerInertia = 2;
inline constexpr UINT_PTR kTimerRescan = 3;
inline constexpr UINT_PTR kTimerSearchDebounce = 4;
inline constexpr UINT_PTR kTimerUpdateCheck = 5;

inline constexpr WORD kCtrlSearchEdit = 4100;

inline constexpr float kTopBarH = 54.0f;
inline constexpr float kSearchBarTop = 54.0f;
inline constexpr float kSearchBarH = 38.0f;
inline constexpr float kSearchSectionH = 46.0f;
inline constexpr float kChipBarTop = 100.0f;
inline constexpr float kChipBarBot = 128.0f;
inline constexpr float kChipSectionH = 36.0f;

inline constexpr WORD kCmdTrayShow = 5001;
inline constexpr WORD kCmdTrayPlayPause = 5002;
inline constexpr WORD kCmdTrayNext = 5003;
inline constexpr WORD kCmdTrayQuit = 5004;
inline constexpr WORD kCmdTrayPrev = 5005;

inline constexpr WORD kCmdThemeGoldAuto = 5100;
inline constexpr WORD kCmdThemePaper = 5101;
inline constexpr WORD kCmdThemeGold = 5102;
inline constexpr WORD kCmdThemeAuto = 5103;
inline constexpr WORD kCmdThemePorcelain = 5104;
inline constexpr WORD kCmdThemeObsidian = 5105;
inline constexpr WORD kCmdThemeMintAuto = 5106;
inline constexpr WORD kCmdThemeMint = 5107;
inline constexpr WORD kCmdThemeForest = 5108;

inline constexpr WORD kCmdQualStandard = 5150;
inline constexpr WORD kCmdQualHigh = 5151;
inline constexpr WORD kCmdQualLossless = 5152;

inline constexpr WORD kCmdPickMusicDir = 5201;
inline constexpr WORD kCmdAbout = 5206;
inline constexpr WORD kCmdNewPlaylist = 5208;
inline constexpr WORD kCmdClearPersonal = 5213;
inline constexpr WORD kCmdToggleProxy = 5215;
inline constexpr WORD kCmdVipDialog = 5230;
inline constexpr WORD kCmdSourcesDialog = 5231;

inline constexpr WORD kCmdPodCountryBase = 5500;
inline constexpr WORD kCmdPodBoardBase = 5550;
inline constexpr WORD kCmdRadioCountryBase = 5600;

struct UiTaskPayload {
  std::function<void()> fn;
};

inline const char* tab_key(MainTab tab) {
  switch (tab) {
    case MainTab::Library: return "library";
    case MainTab::Podcast: return "podcast";
    case MainTab::Radio: return "radio";
    case MainTab::Mine: return "mine";
    default: return "online";
  }
}

inline MainTab tab_from_key(const std::string& key) {
  if (key == "library") return MainTab::Library;
  if (key == "podcast") return MainTab::Podcast;
  if (key == "radio") return MainTab::Radio;
  if (key == "mine") return MainTab::Mine;
  return MainTab::Discover;
}

inline bool is_episode_finished(const UserStore& personal, const TrackItem& ep) {
  auto it = personal.progress.find(ep.canonical_key());
  return it != personal.progress.end() && it->second.played;
}


inline TrackItem feed_to_row(const PodcastFeed& f) {
  TrackItem row;
  row.kind = "podcast_feed";
  row.rid = f.id;
  row.title = f.name;
  row.artist = f.category.empty() ? tr_u8("播客频道", "Podcast channel") : f.category;
  row.category = f.category;
  row.url = f.url;
  row.pic = f.pic;
  row.source = f.source;
  row.key = "podcast_feed:" + (f.url.empty() ? f.id : f.url);
  return row;
}

inline const wchar_t* sort_label_w(const std::string& s) {
  if (s == "title") return tr(L"标题升序", L"Title↑");
  if (s == "title_desc") return tr(L"标题降序", L"Title↓");
  if (s == "artist") return tr(L"歌手升序", L"Artist↑");
  if (s == "artist_desc") return tr(L"歌手降序", L"Artist↓");
  return tr(L"默认排序", L"Default");
}

inline std::string next_sort_mode(const std::string& cur, bool allow_default = true) {
  if (cur == "title") return "title_desc";
  if (cur == "title_desc") return "artist";
  if (cur == "artist") return "artist_desc";
  if (cur == "artist_desc") return allow_default ? "" : "title";
  return "title";
}

inline void sort_tracks_range(std::vector<TrackItem>::iterator first, std::vector<TrackItem>::iterator last, const std::string& sort, int* cur_idx = nullptr) {
  if ((sort != "title" && sort != "title_desc" && sort != "artist" && sort != "artist_desc") || last - first < 2) return;
  auto cmp = [](const std::string& a, const std::string& b) {
    std::wstring wa = utf8_to_wide(a), wb = utf8_to_wide(b);
    int r = CompareStringEx(L"zh-CN", NORM_IGNORECASE | SORT_DIGITSASNUMBERS,
                            wa.c_str(), static_cast<int>(wa.size()),
                            wb.c_str(), static_cast<int>(wb.size()),
                            nullptr, nullptr, 0);
    return r ? r : (wa < wb ? CSTR_LESS_THAN : (wa > wb ? CSTR_GREATER_THAN : CSTR_EQUAL));
  };
  bool by_artist = sort.starts_with("artist");
  int want = sort.ends_with("_desc") ? CSTR_GREATER_THAN : CSTR_LESS_THAN;
  auto less = [&](const TrackItem& a, const TrackItem& b) {
    if (by_artist) {
      int r = cmp(a.artist.empty() ? a.title : a.artist, b.artist.empty() ? b.title : b.artist);
      if (r != CSTR_EQUAL) return r == want;
    }
    return cmp(a.title, b.title) == want;
  };
  if (!cur_idx || *cur_idx < 0 || *cur_idx >= static_cast<int>(last - first)) { std::stable_sort(first, last, less); return; }
  struct Tagged { TrackItem item; bool cur; };
  std::vector<Tagged> buf;
  buf.reserve(static_cast<size_t>(last - first));
  for (auto it = first; it != last; ++it) buf.push_back({std::move(*it), (it - first) == *cur_idx});
  std::stable_sort(buf.begin(), buf.end(), [&](const Tagged& a, const Tagged& b) { return less(a.item, b.item); });
  auto it = first;
  for (size_t i = 0; i < buf.size(); ++i, ++it) { if (buf[i].cur) *cur_idx = static_cast<int>(i); *it = std::move(buf[i].item); }
}

inline void sort_local_items(std::vector<TrackItem>& list, const std::string& sort) {
  if (sort.empty() || list.size() < 2) return;
  auto mid = std::stable_partition(list.begin(), list.end(), [](const TrackItem& t) { return t.kind == "playlist"; });
  sort_tracks_range(list.begin(), mid, sort.ends_with("_desc") ? "title_desc" : "title");
  sort_tracks_range(mid, list.end(), sort);
}

inline std::string podcast_country_label(const std::string& code) {
  return code.empty() ? tr_u8("中国", "China") : TrackItem::region_badge_name(code, false);
}

inline std::string podcast_board_label(const std::string& genre,
                                const std::vector<PodcastBoard>& boards) {
  for (const auto& b : boards) if (b.id == genre) return b.name;
  return tr_u8("总榜", "Top Charts");
}

inline std::string radio_country_label(const std::string& code,
                                const std::vector<CountryOption>& countries) {
  if (code.empty()) return tr_u8("全球", "Global");
  std::string mapped = TrackItem::region_badge_name(code, true);
  if (_stricmp(mapped.c_str(), code.c_str()) != 0) return mapped;
  for (const auto& c : countries) if (c.id == code) return c.name;
  return code;
}

inline std::wstring region_flag_badge(const std::string& code) {
  if (code.empty()) return L"🌐";
  std::wstring out;
  for (char ch : code) {
    if (ch >= 'a' && ch <= 'z') out.push_back(static_cast<wchar_t>(ch - 'a' + 'A'));
    else if (ch >= 'A' && ch <= 'Z') out.push_back(static_cast<wchar_t>(ch));
  }
  if (out.size() > 3) out.resize(3);
  return out;
}

inline D2D1_RECT_F inline_search_rect(float dip_w, float left_x = 18.0f) {
  return D2D1::RectF(left_x, kSearchBarTop, (std::max)(left_x + 120.0f, dip_w - 18.0f), kSearchBarTop + kSearchBarH);
}

inline D2D1_RECT_F inline_search_clear_rect(float dip_w, float left_x = 18.0f) {
  D2D1_RECT_F s = inline_search_rect(dip_w, left_x);
  return D2D1::RectF(s.right - 66.0f, s.top + 7.0f, s.right - 42.0f, s.bottom - 7.0f);
}

inline D2D1_RECT_F inline_search_submit_rect(float dip_w, float left_x = 18.0f) {
  D2D1_RECT_F s = inline_search_rect(dip_w, left_x);
  return D2D1::RectF(s.right - 36.0f, s.top + 5.0f, s.right - 8.0f, s.bottom - 5.0f);
}

inline bool should_collapse_plain_sources(float win_w, const std::vector<std::wstring>& plain_labels,
                                          const std::vector<std::wstring>& region_labels) {
  if (plain_labels.size() <= 1) return false;
  auto est_w = [](const std::wstring& s) {
    float w = 0.0f;
    for (wchar_t ch : s) w += (ch < 128) ? 8.5f : 15.0f;
    return w;
  };
  float plain_w = 0.0f;
  for (const auto& l : plain_labels) plain_w += est_w(l) + 24.0f;
  float region_w = 0.0f;
  for (const auto& l : region_labels) region_w += est_w(l) + 38.0f;
  float gaps = static_cast<float>((std::max)(0, static_cast<int>(plain_labels.size() + region_labels.size()) - 1)) * 3.0f;
  float expanded_w = plain_w + region_w + gaps + 12.0f;
  float avail = win_w - 36.0f - 180.0f;
  return expanded_w > avail;
}

inline COLORREF d2d_to_colorref(const D2D1_COLOR_F& c) {
  auto ch = [](float v) -> BYTE {
    return static_cast<BYTE>(std::clamp(static_cast<int>(v * 255.0f + 0.5f), 0, 255));
  };
  return RGB(ch(c.r), ch(c.g), ch(c.b));
}

inline const wchar_t* search_placeholder_for_tab(MainTab tab) {
  switch (tab) {
    case MainTab::Library: return tr(L"歌曲、歌手或天书", L"Song, artist, or Tianshu");
    case MainTab::Podcast: return tr(L"播客或链接", L"Podcast or link");
    case MainTab::Radio: return tr(L"电台或链接", L"Radio or link");
    case MainTab::Mine: return tr(L"名称、歌手或天书", L"Name, artist, or Tianshu");
    default: return tr(L"歌曲、歌手或链接", L"Song, artist, or link");
  }
}

inline float chip_width(const std::wstring& label) {
  float w = 0.0f;
  for (wchar_t ch : label) w += (ch < 128) ? 7.8f : 13.0f;
  return std::clamp(w + 24.0f, 44.0f, 150.0f);
}

template <typename Chip>
int hit_test_chip(const std::vector<Chip>& chips, float scroll_x, float dip_x) {
  float cx = 18.0f - scroll_x;
  for (size_t i = 0; i < chips.size(); ++i) {
    float cw = chip_width(chips[i].label);
    if (dip_x >= cx && dip_x <= cx + cw) return static_cast<int>(i);
    cx += cw + 8.0f;
  }
  return -1;
}

inline std::vector<TrackItem> dedup_append(std::vector<TrackItem>& dst, std::vector<TrackItem>& src) {
  std::unordered_set<std::string> seen;
  seen.reserve(dst.size());
  for (const auto& t : dst) seen.insert(t.canonical_key());
  std::vector<TrackItem> fresh;
  for (auto& t : src) if (seen.insert(t.canonical_key()).second) fresh.push_back(std::move(t));
  if (!fresh.empty()) dst.insert(dst.end(), fresh.begin(), fresh.end());
  return fresh;
}

inline bool in_rect(const D2D1_RECT_F& r, float x, float y) {
  return r.right > r.left && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
}

inline POINT dip_to_screen(HWND hwnd, float dpi, float dip_x, float dip_y) {
  POINT pt{static_cast<LONG>(dip_x * dpi / 96.0f), static_cast<LONG>(dip_y * dpi / 96.0f)};
  ClientToScreen(hwnd, &pt);
  return pt;
}

inline PodcastFeed track_to_podcast_feed(const TrackItem& t) {
  return {t.rid.empty() ? t.url : t.rid, t.title,
          t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source};
}

inline void open_local_folder(HWND hwnd, const std::string& root_dir, const std::string& sub) {
  if (root_dir.empty()) return;
  std::string p = (sub.empty() || sub == "." || sub == "*") ? root_dir : (root_dir + "\\" + sub);
  std::replace(p.begin(), p.end(), '/', '\\');
  ShellExecuteW(hwnd, L"open", utf8_to_wide(p).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}

template <typename Item>
inline void menu_add(std::vector<Item>& items, std::wstring label, std::function<void()> fn,
                     bool disabled = false, bool checked = false, bool danger = false,
                     std::wstring badge = L"", IconKind icon = IconKind::Count) {
  items.push_back({false, disabled, checked, danger, std::move(label), std::move(badge), std::move(fn), icon});
}

template <typename Item>
inline void menu_sep(std::vector<Item>& items) {
  if (!items.empty() && !items.back().is_separator) {
    Item sep;
    sep.is_separator = true;
    items.push_back(std::move(sep));
  }
}

}  // namespace muziko
