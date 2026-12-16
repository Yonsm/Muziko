#include "ui/main_window_internal.hpp"
#include "core/muziko_bridge.hpp"
#include "ui/dialogs.hpp"

#include <shellapi.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cwchar>
#include <optional>

namespace muziko {
namespace {

constexpr float kMenuPadY = 6.0f, kMenuItemH = 34.0f, kMenuSepH = 9.0f;

void fill_rr(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, D2D1_RECT_F rc, float r, D2D1_COLOR_F col) {
  b->SetColor(col); dc->FillRoundedRectangle(D2D1::RoundedRect(rc, r, r), b);
}
void stroke_rr(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, D2D1_RECT_F rc, float r, D2D1_COLOR_F col, float w = 1.0f) {
  b->SetColor(col); dc->DrawRoundedRectangle(D2D1::RoundedRect(rc, r, r), b, w);
}
void card_rr(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, D2D1_RECT_F rc, float r, D2D1_COLOR_F fill, D2D1_COLOR_F border, float bw = 1.0f) {
  fill_rr(dc, b, rc, r, fill); stroke_rr(dc, b, rc, r, border, bw);
}
void draw_txt(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, IDWriteTextFormat* fmt, D2D1_RECT_F rc, const std::wstring& s, D2D1_COLOR_F col) {
  b->SetColor(col); dc->DrawText(s.c_str(), static_cast<UINT32>(s.size()), fmt, rc, b);
}
void draw_txt(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, IDWriteTextFormat* fmt, D2D1_RECT_F rc, const wchar_t* s, D2D1_COLOR_F col) {
  b->SetColor(col); dc->DrawText(s, static_cast<UINT32>(wcslen(s)), fmt, rc, b);
}
void draw_pill(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, IDWriteTextFormat* fmt, D2D1_RECT_F rc, float r,
               const std::wstring& lbl, D2D1_COLOR_F bg, D2D1_COLOR_F fg, const D2D1_COLOR_F* border = nullptr, float bw = 0.75f) {
  fill_rr(dc, b, rc, r, bg);
  if (border) stroke_rr(dc, b, rc, r, *border, bw);
  draw_txt(dc, b, fmt, rc, lbl, fg);
}
void draw_shadow_card(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* b, D2D1_RECT_F pr, float r, float sh_r, float sh_bot_extra, float sh_alpha, const ThemePalette& theme) {
  fill_rr(dc, b, {pr.left, pr.top + 4.0f, pr.right, pr.bottom + sh_bot_extra}, sh_r, D2D1::ColorF(0.0f, 0.0f, 0.0f, sh_alpha));
  card_rr(dc, b, pr, r, theme.card, theme.border, 1.0f);
}
float measure_text_w(IDWriteFactory1* dw, IDWriteTextFormat* fmt, const std::wstring& s, float max_w, float max_h, float fallback) {
  Microsoft::WRL::ComPtr<IDWriteTextLayout> lay; DWRITE_TEXT_METRICS tm{};
  if (dw && fmt && SUCCEEDED(dw->CreateTextLayout(s.c_str(), static_cast<UINT32>(s.size()), fmt, max_w, max_h, lay.GetAddressOf())) &&
      lay && SUCCEEDED(lay->GetMetrics(&tm))) return std::ceil(tm.widthIncludingTrailingWhitespace);
  return fallback;
}
inline bool color_eq(const D2D1_COLOR_F& a, const D2D1_COLOR_F& b) {
  return a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a;
}
template <typename CacheT>
void draw_linear_fade(ID2D1DeviceContext* dc, CacheT& gb,
                      D2D1_RECT_F rc, D2D1_POINT_2F p0, D2D1_POINT_2F p1, D2D1_COLOR_F c0, D2D1_COLOR_F c1) {
  if (!gb.brush || !gb.valid || !color_eq(gb.c0, c0) || !color_eq(gb.c1, c1)) {
    gb.reset();
    D2D1_GRADIENT_STOP stops[2] = {{0.0f, c0}, {1.0f, c1}};
    Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> col;
    if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 2, col.GetAddressOf())) && col &&
        SUCCEEDED(dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties(p0, p1), col.Get(), gb.brush.GetAddressOf()))) {
      gb.c0 = c0; gb.c1 = c1; gb.valid = true;
    }
  }
  if (gb.brush) { gb.brush->SetStartPoint(p0); gb.brush->SetEndPoint(p1); dc->FillRectangle(rc, gb.brush.Get()); }
}
struct SearchHistHit { bool over = false; int row = -1; bool del = false; bool clear = false; };
SearchHistHit hit_search_history(const D2D1_RECT_F& pr, size_t count, float x, float y) {
  SearchHistHit h;
  if (!in_rect(pr, x, y)) return h;
  h.over = true;
  float ry = pr.top + 6.0f, rows_end = ry + static_cast<float>(count) * 34.0f;
  if (y >= ry && y < rows_end) { h.row = static_cast<int>((y - ry) / 34.0f); h.del = (x >= pr.right - 36.0f && x <= pr.right - 10.0f); }
  else if (y >= rows_end + 9.0f && y <= rows_end + 43.0f) h.clear = true;
  return h;
}
template <typename Item>
int hit_popup_item(const D2D1_RECT_F& r, float scroll_y, const std::vector<Item>& items, float x, float y) {
  if (!in_rect(r, x, y)) return -1;
  float cur_y = r.top + kMenuPadY - scroll_y;
  for (int i = 0; i < static_cast<int>(items.size()); ++i) {
    const auto& it = items[static_cast<size_t>(i)];
    float ih = it.is_separator ? kMenuSepH : kMenuItemH;
    if (!it.is_separator && !it.disabled && y >= cur_y && y < cur_y + ih) return i;
    cur_y += ih;
  }
  return -1;
}
std::wstring fmt_count_label(const char* zh, const char* en, size_t n) {
  std::string s = tr_u8(zh, en);
  if (n > 0) s += " (" + std::to_string(n) + ")";
  return utf8_to_wide(s);
}

}  // namespace

D2D1_RECT_F MainWindow::np_queue_card_rect(float w, float dock_top) const {
  if (w >= 1040.0f) {
    const TrackItem* cur = player_.current_track();
    bool can_lrc = cur && cur->kind != "radio" && cur->kind != "podcast";
    float q_w = can_lrc ? std::clamp(w * 0.30f, 300.0f, 376.0f) : std::clamp(w * 0.48f, 360.0f, 520.0f);
    return {w - 18.0f - q_w, kTopBarH + 8.0f, w - 18.0f, dock_top - 10.0f};
  }
  if (w >= 720.0f) {
    float rc_w = w - 36.0f;
    float left_w = std::clamp(rc_w * 0.44f, 300.0f, 380.0f);
    return {18.0f + left_w + 14.0f, kTopBarH + 8.0f, w - 18.0f, dock_top - 10.0f};
  }
  return {18.0f, kTopBarH + 6.0f, w - 18.0f, dock_top - 10.0f};
}

bool MainWindow::ensure_paint_resources() {
  ID2D1DeviceContext* dc = d2d_.dc();
  IDWriteFactory1* dw = d2d_.dwrite();
  if (!dc || !dw) return false;
  uint32_t gen = d2d_.device_generation();
  if (!brush_ || paint_res_gen_ != gen) {
    brush_.Reset();
    reset_gradient_brushes();
    if (FAILED(dc->CreateSolidColorBrush(theme_.text_primary, brush_.GetAddressOf())) || !brush_) return false;
    paint_res_gen_ = gen;
  }
  if (!title_fmt_) {
    if (FAILED(dw->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_BOLD, DWRITE_FONT_STYLE_NORMAL,
                                    DWRITE_FONT_STRETCH_NORMAL, 18.5f, L"zh-CN", title_fmt_.GetAddressOf())) || !title_fmt_) return false;
    title_fmt_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  }
  struct FmtSpec { Microsoft::WRL::ComPtr<IDWriteTextFormat>* dst; DWRITE_FONT_WEIGHT w; float sz; bool ctr; bool ell; bool vctr; };
  FmtSpec specs[] = {
      {&btn_fmt_, DWRITE_FONT_WEIGHT_MEDIUM, 12.5f, true, false, false},
      {&lrc_fmt_, DWRITE_FONT_WEIGHT_MEDIUM, 19.0f, true, true, false},
      {&lrc_active_fmt_, DWRITE_FONT_WEIGHT_SEMI_BOLD, 21.0f, true, true, false},
      {&search_hist_fmt_, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, true},
      {&search_bar_fmt_, DWRITE_FONT_WEIGHT_NORMAL, 14.0f, false, true, true},
      {&np_title_fmt_, DWRITE_FONT_WEIGHT_BOLD, 18.5f, false, true, false},
      {&np_sub_fmt_, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, false},
      {&np_tag_fmt_, DWRITE_FONT_WEIGHT_MEDIUM, 11.0f, true, true, false},
      {&sub_brand_fmt_, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, true},
      {&menu_fmt_, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, true},
  };
  for (auto& sp : specs) {
    if (!make_text_format(dw, sp.w, sp.sz, sp.ctr, sp.ell, *sp.dst)) return false;
    if (sp.vctr && *sp.dst) (*sp.dst)->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  }
  return true;
}

const std::vector<MainWindow::ChipItem>& MainWindow::get_chips() {
  if (!chips_cached_) {
    cached_chips_ = build_chips();
    chips_cached_ = true;
    int active_idx = -1;
    for (int i = static_cast<int>(cached_chips_.size()) - 1; i >= 0; --i) {
      if (cached_chips_[static_cast<size_t>(i)].selected) { active_idx = i; break; }
    }
    std::wstring active_label = active_idx >= 0 ? cached_chips_[static_cast<size_t>(active_idx)].label : L"";
    if (active_tab_ != last_active_chip_tab_ || active_idx != last_active_chip_idx_ || active_label != last_active_chip_label_) {
      bool tab_changed = (active_tab_ != last_active_chip_tab_);
      last_active_chip_tab_ = active_tab_;
      last_active_chip_idx_ = active_idx;
      last_active_chip_label_ = active_label;
      if (active_idx >= 0) ensure_chip_visible(active_idx, !tab_changed);
    }
  }
  return cached_chips_;
}

void MainWindow::ensure_chip_visible(int idx, bool animate) {
  const auto& chips = get_chips();
  float vis_w = d2d_.dip_width() - 36.0f;
  if (idx < 0 || idx >= static_cast<int>(chips.size()) || vis_w <= 0.0f) return;
  float total_w = 0.0f, target_l = 0.0f, target_r = 0.0f;
  for (size_t i = 0; i < chips.size(); ++i) {
    float cw = chip_width(chips[i].label);
    if (static_cast<int>(i) == idx) { target_l = total_w; target_r = total_w + cw; }
    total_w += cw + 8.0f;
  }
  chip_max_scroll_ = (std::max)(0.0f, total_w - 8.0f - vis_w);
  chip_scroll_x_ = std::clamp(chip_scroll_x_, 0.0f, chip_max_scroll_);
  if (chip_max_scroll_ <= 0.0f) { chip_scroll_target_x_ = 0.0f; chip_scroll_anim_ = false; return; }
  float pad = (chip_max_scroll_ > 2.0f) ? 36.0f : 12.0f;
  float next_x = chip_scroll_x_;
  if (target_l - pad < next_x) next_x = std::clamp(target_l - pad, 0.0f, chip_max_scroll_);
  else if (target_r + pad > next_x + vis_w) next_x = std::clamp(target_r + pad - vis_w, 0.0f, chip_max_scroll_);
  if (animate && std::fabs(next_x - chip_scroll_x_) > 0.6f) {
    chip_scroll_target_x_ = next_x;
    chip_scroll_anim_ = true;
    SetTimer(hwnd_, kTimerInertia, 16, nullptr);
  } else {
    chip_scroll_x_ = next_x;
    chip_scroll_target_x_ = next_x;
    chip_scroll_anim_ = false;
  }
}

void MainWindow::apply_online_source(const std::string& src) {
  if (active_online_source_ != src) {
    active_online_source_ = src;
    user_store_.online_source = src;
    user_store_.save();
  }
  if (!search_query_.empty()) { load_discover(); return; }
  std::string next_bid;
  for (const auto& b : boards_) {
    if (src.empty() || b.source == src) {
      if (b.id == active_board_id_) { next_bid = b.id; break; }
      if (next_bid.empty()) next_bid = b.id;
    }
  }
  if (next_bid.empty()) {
    ++req_gen_;
    set_tab_loading(MainTab::Discover, false);
    active_board_id_.clear();
    board_offset_ = 0; board_has_more_ = false; board_loading_more_ = false;
    discover_tracks_.clear();
    list_.set_error("");
    list_.set_empty_state(tr(L"输入歌名或歌手搜索", L"Search by song or artist"), L"");
    set_list_items(discover_tracks_);
    sync_list_footer();
    invalidate();
    return;
  }
  if (next_bid == active_board_id_) { invalidate(); return; }
  active_board_id_ = next_bid;
  board_offset_ = 0; board_has_more_ = true; board_loading_more_ = false;
  sync_list_footer();
  tab_loaded(MainTab::Discover) = false;
  set_tab_loading(MainTab::Discover, true);
  invalidate();
  uint32_t gen = ++req_gen_;
  run_bg_task([this, gen, next_bid]() -> std::function<void()> {
    MuzikoClient cli; std::vector<TrackItem> items; bool has_more = false; std::string err;
    cli.fetch_board_tracks(next_bid, 30, 0, items, has_more, err);
    return [this, gen, has_more, items = std::move(items), err]() mutable {
      if (gen != req_gen_) return;
      set_tab_loading(MainTab::Discover, false);
      list_.set_error((!err.empty() && items.empty()) ? err : "");
      bool is_pl = std::any_of(boards_.begin(), boards_.end(), [this](const BoardInfo& b) { return b.id == active_board_id_ && b.is_playlists(); });
      list_.set_empty_state(is_pl ? tr(L"暂无推荐歌单", L"No playlists available") : tr(L"选择榜单或输入歌名搜索", L"Select a chart or search tracks"), L"");
      if (!err.empty() && !items.empty()) show_toast(err, true);
      board_offset_ = static_cast<int>(items.size());
      board_has_more_ = has_more && board_offset_ < 500;
      discover_tracks_ = std::move(items);
      tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
      set_list_items(discover_tracks_);
      invalidate();
    };
  });
}

D2D1_RECT_F MainWindow::search_bar_rect() const {
  float left_x = 18.0f;
  if (overlay_ == OverlayMode::None) {
    left_x = const_cast<MainWindow*>(this)->get_source_bar().right_edge;
  }
  return inline_search_rect(d2d_.dip_width(), left_x);
}

const MainWindow::SourceBarState& MainWindow::get_source_bar() {
  float win_w = d2d_.dip_width();
  if (!source_bar_cached_ || std::fabs(source_bar_cache_w_ - win_w) > 0.5f) {
    source_bar_ = build_source_bar(win_w);
    source_bar_cached_ = true;
    source_bar_cache_w_ = win_w;
    if (source_bar_hover_idx_ >= static_cast<int>(source_bar_.items.size())) source_bar_hover_idx_ = -1;
  }
  return source_bar_;
}

MainWindow::SourceBarState MainWindow::build_source_bar(float win_w) {
  SourceBarState st;
  if (overlay_ != OverlayMode::None) return st;

  if (active_tab_ == MainTab::Discover && summary_.online_sources.size() > 1) {
    struct Entry { std::string id; std::wstring label; };
    std::vector<Entry> entries;
    entries.push_back({"", tr(L"全部", L"All")});
    for (const auto& src : summary_.online_sources) {
      entries.push_back({src, utf8_to_wide(summary_.source_short_name(src))});
    }
    std::vector<std::wstring> plain_labels;
    plain_labels.reserve(entries.size());
    for (const auto& e : entries) plain_labels.push_back(e.label);
    bool collapse = should_collapse_plain_sources(win_w, plain_labels, {});
    if (collapse) {
      st.is_standalone_drop = true;
      std::wstring cur_name = entries[0].label;
      for (const auto& e : entries) {
        if (e.id == active_online_source_) { cur_name = e.label; break; }
      }
      st.items.push_back({cur_name, false, true, true, {}, nullptr, [this, entries](D2D1_RECT_F rc) {
        std::vector<PopupMenuItem> items;
        for (const auto& e : entries) {
          menu_add(items, e.label, [this, id = e.id]() { apply_online_source(id); }, false, active_online_source_ == e.id);
        }
        open_popup_menu(dip_to_screen(hwnd_, d2d_.dpi(), rc.left, rc.bottom + 4.0f), false, std::move(items));
      }});
    } else {
      for (const auto& e : entries) {
        st.items.push_back({e.label, active_online_source_ == e.id, false, entries.size() > 1, {}, [this, id = e.id]() { apply_online_source(id); }, nullptr});
      }
    }
  } else if (active_tab_ == MainTab::Podcast || active_tab_ == MainTab::Radio) {
    bool is_pod = (active_tab_ == MainTab::Podcast);
    const char* kind = is_pod ? "podcast" : "radio";
    const auto& enabled = is_pod ? enabled_podcast_sources_ : enabled_radio_sources_;
    const std::string& cur_src = is_pod ? user_store_.podcast_source : user_store_.radio_source;
    auto src_label = [&](const std::string& s) {
      return utf8_to_wide(is_pod ? summary_.podcast_source_label(s) : summary_.radio_source_label(s));
    };
    auto select_src = [this, is_pod](const std::string& src) {
      if (is_pod) {
        if (user_store_.podcast_source != src) {
          active_podcast_cat_.clear();
          user_store_.podcast_source = src;
          user_store_.save();
          load_podcasts();
        }
      } else if (user_store_.radio_source != src) {
        user_store_.radio_source = src;
        user_store_.save();
        radio_boards_.clear();
        active_radio_cat_.clear();
        active_radio_board_.clear();
        load_radios();
      }
    };

    std::vector<std::string> plain_srcs, region_srcs;
    for (const auto& s : enabled) {
      const auto* m = summary_.find_source_meta(s, kind);
      if (m && m->region) region_srcs.push_back(s);
      else plain_srcs.push_back(s);
    }
    if (enabled.size() > 1 || !region_srcs.empty()) {
      std::vector<std::wstring> plain_labels, region_labels;
      for (const auto& s : plain_srcs) plain_labels.push_back(src_label(s));
      std::wstring cur_reg = utf8_to_wide(is_pod ? podcast_country_label(user_store_.podcast_country)
                                                 : radio_country_label(user_store_.radio_country, radio_countries_));
      for (const auto& rid : region_srcs) {
        region_labels.push_back(region_srcs.size() > 1 ? (src_label(rid) + L"·" + cur_reg) : cur_reg);
      }
      bool collapse = should_collapse_plain_sources(win_w, plain_labels, region_labels);
      bool multi_seg = (collapse ? 1 : plain_srcs.size()) + region_srcs.size() > 1;
      if (collapse && !plain_srcs.empty()) {
        std::string active_plain;
        for (const auto& s : plain_srcs) if (cur_src == s) { active_plain = s; break; }
        std::wstring cur_lbl = src_label(active_plain.empty() ? plain_srcs[0] : active_plain);
        st.items.push_back({cur_lbl, !active_plain.empty(), true, multi_seg, {},
          [select_src, first = plain_srcs[0]]() { select_src(first); },
          [this, plain_srcs, src_label, select_src, is_pod](D2D1_RECT_F rc) {
            const std::string& now_src = is_pod ? user_store_.podcast_source : user_store_.radio_source;
            std::vector<PopupMenuItem> items;
            for (const auto& s : plain_srcs) {
              menu_add(items, src_label(s), [select_src, s]() { select_src(s); }, false, now_src == s);
            }
            open_popup_menu(dip_to_screen(hwnd_, d2d_.dpi(), rc.left, rc.bottom + 4.0f), false, std::move(items));
          }});
      } else {
        for (size_t i = 0; i < plain_srcs.size(); ++i) {
          const auto& s = plain_srcs[i];
          st.items.push_back({plain_labels[i], multi_seg && cur_src == s, false, multi_seg, {}, [select_src, s]() { select_src(s); }, nullptr});
        }
      }
      for (size_t i = 0; i < region_srcs.size(); ++i) {
        const auto& rid = region_srcs[i];
        st.items.push_back({region_labels[i], cur_src == rid, true, multi_seg, {},
          [select_src, rid]() { select_src(rid); },
          [this, is_pod, rid](D2D1_RECT_F rc) {
            POINT pt = dip_to_screen(hwnd_, d2d_.dpi(), rc.left, rc.bottom + 4.0f);
            if (is_pod) open_podcast_country_menu(pt, rid);
            else open_radio_country_menu(pt, rid);
          }});
      }
      if (st.items.size() == 1 && st.items[0].has_dropdown && !multi_seg) st.is_standalone_drop = true;
    }
  }

  if (st.items.empty()) {
    st.right_edge = 18.0f;
    return st;
  }

  IDWriteFactory1* dw = d2d_.dwrite();
  if (!btn_fmt_) ensure_paint_resources();
  if (st.is_standalone_drop) {
    float tw = measure_text_w(dw, btn_fmt_.Get(), st.items[0].label, 240.0f, 28.0f, 48.0f);
    float w_pill = tw + 38.0f;
    st.bar_rc = {18.0f, kSearchBarTop, 18.0f + w_pill, kSearchBarTop + kSearchBarH};
    st.items[0].rc = st.bar_rc;
    st.right_edge = st.bar_rc.right + 10.0f;
  } else {
    float cx = 18.0f + 4.0f;
    float iy0 = kSearchBarTop + 4.0f;
    float iy1 = kSearchBarTop + kSearchBarH - 4.0f;
    for (auto& item : st.items) {
      float tw = measure_text_w(dw, btn_fmt_.Get(), item.label, 240.0f, 28.0f, 48.0f);
      float iw = tw + (item.has_dropdown ? 38.0f : 24.0f);
      item.rc = {cx, iy0, cx + iw, iy1};
      cx += iw + 3.0f;
    }
    st.bar_rc = {18.0f, kSearchBarTop, cx - 3.0f + 4.0f, kSearchBarTop + kSearchBarH};
    st.right_edge = st.bar_rc.right + 10.0f;
  }
  return st;
}

std::vector<MainWindow::ChipItem> MainWindow::build_chips() {
  std::vector<ChipItem> chips;

  if (active_tab_ == MainTab::Discover) {
    auto load_board = [this](const std::string& bid, bool clear_query) {
      active_board_id_ = bid;
      if (clear_query) { search_query_.clear(); tab_queries_[static_cast<size_t>(MainTab::Discover)].clear(); set_search_edit_text(""); }
      board_offset_ = 0; board_has_more_ = true; board_loading_more_ = false;
      sync_list_footer(); tab_loaded(MainTab::Discover) = false; set_tab_loading(MainTab::Discover, true); invalidate();
      uint32_t gen = ++req_gen_;
      run_bg_task([this, gen, bid]() -> std::function<void()> {
        MuzikoClient cli; std::vector<TrackItem> items; bool has_more = false; std::string err;
        cli.fetch_board_tracks(bid, 30, 0, items, has_more, err);
        return [this, gen, has_more, items = std::move(items), err]() mutable {
          if (gen != req_gen_) return;
          set_tab_loading(MainTab::Discover, false);
          list_.set_error((!err.empty() && items.empty()) ? err : "");
          bool is_pl = std::any_of(boards_.begin(), boards_.end(), [this](const BoardInfo& b) { return b.id == active_board_id_ && b.is_playlists(); });
          list_.set_empty_state(is_pl ? tr(L"暂无推荐歌单", L"No playlists available") : tr(L"选择榜单或输入歌名搜索", L"Select a chart or search tracks"), L"");
          if (!err.empty() && !items.empty()) show_toast(err, true);
          board_offset_ = static_cast<int>(items.size());
          board_has_more_ = has_more && board_offset_ < 500;
          discover_tracks_ = std::move(items);
          tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
          set_list_items(discover_tracks_); invalidate();
        };
      });
    };
    if (!search_query_.empty()) chips.push_back({tr(L"搜索结果 · ", L"Results · ") + std::to_wstring(list_.items().size()), true, [](float) {}});
    for (const auto& b : boards_) {
      if (!active_online_source_.empty() && b.source != active_online_source_) continue;
      std::string bid = b.id;
      chips.push_back({utf8_to_wide(b.name), search_query_.empty() && bid == active_board_id_, [load_board, bid](float) { load_board(bid, true); }});
    }
  } else if (active_tab_ == MainTab::Library && !local_dirs_.empty()) {
    auto ait = local_dir_counts_.find("");
    int all_n = (ait != local_dir_counts_.end() && ait->second > 0) ? ait->second : local_total_;
    chips.push_back({utf8_to_wide(std::string(tr_u8("全部 (", "All (")) + std::to_string(all_n) + ")"), local_dir_filter_.empty(), [this](float) { load_library(search_query_, ""); }});
    for (const auto& dir : local_dirs_) {
      std::wstring label = (dir == ".") ? tr(L"曲库", L"Library") : utf8_to_wide(dir);
      if (auto cit = local_dir_counts_.find(dir); cit != local_dir_counts_.end() && cit->second > 0) label += L" (" + std::to_wstring(cit->second) + L")";
      chips.push_back({std::move(label), dir == local_dir_filter_, [this, dir](float) { load_library(search_query_, dir); }});
    }
  } else if (active_tab_ == MainTab::Podcast) {
    bool is_remote = summary_.feed_is_remote("podcast", user_store_.podcast_source);
    if (!search_query_.empty()) chips.push_back({tr(L"搜索结果 · ", L"Results · ") + std::to_wstring(feeds_.size()), true, [](float) {}});
    if (is_remote) {
      for (const auto& b : podcast_boards_) {
        std::string bid = b.id;
        chips.push_back({utf8_to_wide(b.name), search_query_.empty() && active_podcast_genre_ == bid, [this, bid](float) {
          if (active_podcast_genre_ != bid || feeds_.empty()) {
            search_query_.clear();
            tab_queries_[static_cast<size_t>(MainTab::Podcast)].clear();
            set_search_edit_text("");
            active_podcast_genre_ = bid;
            load_podcasts();
          }
        }});
      }
    } else if (search_query_.empty()) {
      std::vector<std::string> cats;
      std::map<std::string, int> counts;
      for (const auto& f : feeds_) {
        if (f.category.empty()) continue;
        if (counts[f.category]++ == 0) cats.push_back(f.category);
      }
      if (cats.size() >= 2) {
        auto pick_cat = [this](const std::string& cat) { active_podcast_cat_ = cat; apply_podcast_filter(); };
        chips.push_back({fmt_count_label("全部", "All", feeds_.size()), active_podcast_cat_.empty(), [pick_cat](float) { pick_cat(""); }});
        for (const auto& c : cats) {
          std::string lbl = c + " (" + std::to_string(counts[c]) + ")";
          chips.push_back({utf8_to_wide(lbl), active_podcast_cat_ == c, [pick_cat, c](float) { pick_cat(c); }});
        }
      }
    }
  } else if (active_tab_ == MainTab::Radio) {
    if (!search_query_.empty()) chips.push_back({tr(L"搜索结果 · ", L"Results · ") + std::to_wstring(list_.items().size()), true, [](float) {}});
    if (summary_.feed_is_remote("radio", user_store_.radio_source)) {
      for (const auto& b : radio_boards_) {
        std::string bid = b.id;
        chips.push_back({utf8_to_wide(b.name), search_query_.empty() && bid == active_radio_board_, [this, bid](float) {
          search_query_.clear();
          tab_queries_[static_cast<size_t>(MainTab::Radio)].clear();
          set_search_edit_text("");
          active_radio_board_ = bid;
          load_radios();
        }});
      }
    } else if (search_query_.empty() && !radio_all_stations_.empty()) {
      auto pick_cat = [this](const std::string& cat) { active_radio_cat_ = cat; apply_radio_filter(); };
      chips.push_back({fmt_count_label("全部", "All", radio_all_stations_.size()), active_radio_cat_.empty(), [pick_cat](float) { pick_cat(""); }});
      for (const auto& c : radio_categories_) {
        size_t cnt = 0;
        for (const auto& s : radio_all_stations_) if (s.category == c) ++cnt;
        std::string lbl = cnt > 0 ? (c + " (" + std::to_string(cnt) + ")") : c;
        chips.push_back({utf8_to_wide(lbl), active_radio_cat_ == c, [pick_cat, c](float) { pick_cat(c); }});
      }
    }
  } else if (active_tab_ == MainTab::Mine) {
    chips.push_back({tr(L"最近播放", L"Recent"), mine_sub_ == MineSubTab::History, [this](float) { show_mine_sub(MineSubTab::History); }});
    chips.push_back({fmt_count_label("音乐收藏", "Music", user_store_.favorites.size()), mine_sub_ == MineSubTab::Favorites, [this](float) { show_mine_sub(MineSubTab::Favorites); }});
    size_t pod_n = user_store_.podcast_subs.size() + user_store_.podcast_fav_episodes.size();
    if (!enabled_podcast_sources_.empty() && pod_n > 0)
      chips.push_back({fmt_count_label("播客收藏", "Podcast", pod_n), mine_sub_ == MineSubTab::Podcast, [this](float) { show_mine_sub(MineSubTab::Podcast); }});
    if (!enabled_radio_sources_.empty() && !user_store_.radio_subs.empty())
      chips.push_back({fmt_count_label("电台收藏", "Radio", user_store_.radio_subs.size()), mine_sub_ == MineSubTab::Radio, [this](float) { show_mine_sub(MineSubTab::Radio); }});
    chips.push_back({fmt_count_label("自建歌单", "Playlists", user_store_.playlists.size()), mine_sub_ == MineSubTab::LocalPlaylists, [this](float) { show_mine_sub(MineSubTab::LocalPlaylists); }});
    for (const auto& src : logged_in_cloud_playlist_sources()) {
      std::string lbl;
      for (const auto& m : summary_.source_meta) if (m.id == src && !m.playlist_name.empty()) { lbl = m.playlist_name; break; }
      if (lbl.empty()) lbl = provider_short_name(src);
      if (auto cit = cloud_playlists_.find(src); cit != cloud_playlists_.end() && !cit->second.empty()) lbl += " (" + std::to_string(cit->second.size()) + ")";
      chips.push_back({utf8_to_wide(lbl), mine_sub_ == MineSubTab::CloudPlaylists && active_cloud_source_ == src, [this, src](float) {
        active_cloud_source_ = src; show_mine_sub(MineSubTab::CloudPlaylists);
      }});
    }
  }
  return chips;
}

void MainWindow::on_paint() {
  uint64_t prev_gen = d2d_.device_generation();
  if (!d2d_.begin_draw()) return;
  if (d2d_.device_generation() != prev_gen) {
    reset_gradient_brushes(); list_.reset_device_resources(); dock_.reset_device_resources();
  }
  img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
  ID2D1DeviceContext* dc = d2d_.dc();
  IDWriteFactory1* dw = d2d_.dwrite();
  dc->Clear(theme_.bg);
  if (!ensure_paint_resources()) { d2d_.end_draw(); return; }

  float w = d2d_.dip_width();
  float h = d2d_.dip_height();
  auto* brush = brush_.Get();
  auto* title_fmt = title_fmt_.Get();
  auto* btn_fmt = btn_fmt_.Get();

  brand_rc_ = {}; lyric_area_rc_ = {}; ov_back_rc_ = {}; ov_seg_playing_rc_ = {}; ov_seg_queue_rc_ = {}; ov_menu_rc_ = {};
  np_stage_rc_ = {}; np_dl_rc_ = {}; np_info_rc_ = {}; np_fav_rc_ = {};
  np_prog_rc_ = {}; np_prev_rc_ = {}; np_play_rc_ = {}; np_next_rc_ = {}; np_mute_rc_ = {}; np_vol_rc_ = {};
  np_tile_count_ = 4;
  for (auto& trc : np_tile_rc_) trc = {};
  q_filter_all_rc_ = {}; q_filter_unplayed_rc_ = {}; slow_cancel_rc_ = {}; dl_cancel_rc_ = {};

  D2D1_COLOR_F top_btn_bg = D2D1::ColorF(theme_.text_primary.r, theme_.text_primary.g, theme_.text_primary.b, theme_.is_dark ? 0.035f : 0.028f);
  auto draw_top_circle_btn = [&](D2D1_RECT_F rc, IconKind ico, float ico_sz, bool hov) {
    fill_rr(dc, brush, rc, 18.0f, hov ? theme_.surface_hover : top_btn_bg);
    brush->SetColor(hov ? theme_.text_primary : theme_.text_secondary);
    dock_.icons().draw(dc, brush, rc, ico, ico_sz);
  };

  bool ov_pushed = false;
  if (overlay_ != OverlayMode::None && overlay_anim_active_ && overlay_anim_ < 0.999f) {
    float alpha = overlay_closing_ ? overlay_anim_ : (0.15f + 0.85f * overlay_anim_);
    float slide = overlay_closing_ ? 18.0f : 24.0f;
    D2D1_LAYER_PARAMETERS1 lp = D2D1::LayerParameters1(
        D2D1::InfiniteRect(), nullptr, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
        D2D1::IdentityMatrix(), alpha);
    dc->PushLayer(lp, nullptr);
    dc->SetTransform(D2D1::Matrix3x2F::Translation(0.0f, (1.0f - overlay_anim_) * slide));
    ov_pushed = true;
  }

  if (overlay_ == OverlayMode::None) {
    std::wstring brand_txt = tr(L"众乐乐", L"Muziko");
    float txt_w = measure_text_w(dw, title_fmt, brand_txt, 200.0f, 40.0f, 64.0f) + 4.0f;
    brand_rc_ = D2D1::RectF(14.0f, 7.0f, 70.0f + txt_w, 47.0f);
    if (brand_hover_) fill_rr(dc, brush, brand_rc_, 11.0f, theme_.surface_hover);
    D2D1_RECT_F badge_rc{18.0f, 7.0f, 58.0f, 47.0f};
    card_rr(dc, brush, badge_rc, 11.0f, brand_hover_ ? theme_.surface_hover : theme_.card, theme_.border, 1.0f);
    brush->SetColor(theme_.accent);
    dock_.icons().draw(dc, brush, badge_rc, IconKind::Brand, 25.0f);
    draw_txt(dc, brush, title_fmt, {66.0f, 7.0f, brand_rc_.right - 4.0f, 47.0f}, brand_txt, brand_hover_ ? theme_.accent : theme_.text_primary);
    auto draw_upd_dot = [&](float x, float y) {
      if (!has_visible_update()) return;
      brush->SetColor(theme_.bg); dc->FillEllipse(D2D1::Ellipse({x, y}, 4.8f, 4.8f), brush);
      brush->SetColor(theme_.accent); dc->FillEllipse(D2D1::Ellipse({x, y}, 3.4f, 3.4f), brush);
    };
    draw_upd_dot(badge_rc.right - 1.0f, badge_rc.top + 1.0f);
    if (w >= 800.0f && sub_brand_fmt_)
      draw_txt(dc, brush, sub_brand_fmt_.Get(), {brand_rc_.right + 8.0f, 10.0f, w - 70.0f, 44.0f}, tr(L"独乐乐 · 不如众乐乐", L"One World · One Rhythm"), theme_.text_secondary);
    ov_menu_rc_ = D2D1::RectF(w - 54.0f, 9.0f, w - 18.0f, 45.0f);
    draw_top_circle_btn(ov_menu_rc_, IconKind::Menu, 18.0f, ov_top_hover_ == 4);
    draw_upd_dot(ov_menu_rc_.right - 5.0f, ov_menu_rc_.top + 5.0f);
  } else {
    std::wstring back_lbl = tr(L"收起", L"Collapse");
    float back_w = measure_text_w(dw, btn_fmt, back_lbl, 120.0f, 36.0f, 28.0f) + 36.0f;
    ov_back_rc_ = D2D1::RectF(18.0f, 9.0f, 18.0f + back_w, 45.0f);
    bool back_hov = (ov_top_hover_ == 1);
    fill_rr(dc, brush, ov_back_rc_, 18.0f, back_hov ? theme_.surface_hover : top_btn_bg);
    D2D1_COLOR_F back_fg = back_hov ? theme_.text_primary : theme_.text_secondary;
    brush->SetColor(back_fg);
    dock_.icons().draw(dc, brush, {ov_back_rc_.left + 8.0f, ov_back_rc_.top, ov_back_rc_.left + 26.0f, ov_back_rc_.bottom}, IconKind::ChevronDown, 16.0f);
    draw_txt(dc, brush, btn_fmt, {ov_back_rc_.left + 24.0f, ov_back_rc_.top, ov_back_rc_.right - 10.0f, ov_back_rc_.bottom}, back_lbl, back_fg);
    if (!np_three_col()) {
      size_t qn = user_store_.queue.size();
      int qi = user_store_.queue_index;
      std::wstring cnt = (qn > 0 && qi >= 0 && qi < static_cast<int>(qn)) ? (std::to_wstring(qi + 1) + L"/" + std::to_wstring(qn)) : std::to_wstring(qn);
      float seg_w = std::clamp(w - (back_w + 26.0f) * 2.0f, 180.0f, 286.0f), seg_l = (w - seg_w) * 0.5f, mid = seg_l + seg_w * 0.5f;
      card_rr(dc, brush, {seg_l, 10.0f, seg_l + seg_w, 44.0f}, 17.0f, theme_.surface, theme_.border, 1.0f);
      ov_seg_playing_rc_ = D2D1::RectF(seg_l + 3.0f, 13.0f, mid - 1.5f, 41.0f);
      ov_seg_queue_rc_ = D2D1::RectF(mid + 1.5f, 13.0f, seg_l + seg_w - 3.0f, 41.0f);
      auto draw_seg = [&](D2D1_RECT_F rc, const std::wstring& lbl, bool active, bool hov) {
        if (active || hov) fill_rr(dc, brush, rc, 14.0f, active ? theme_.accent_soft : theme_.surface_hover);
        draw_txt(dc, brush, btn_fmt, rc, lbl, active ? theme_.accent : (hov ? theme_.text_primary : theme_.text_secondary));
      };
      draw_seg(ov_seg_playing_rc_, tr(L"播放中", L"Playing"), overlay_ == OverlayMode::Lyrics, ov_top_hover_ == 2);
      draw_seg(ov_seg_queue_rc_, tr(L"队列 (", L"Queue (") + cnt + L")", overlay_ == OverlayMode::Queue, ov_top_hover_ == 3);
    }
    if (np_queue_visible() && !user_store_.queue.empty()) {
      ov_menu_rc_ = D2D1::RectF(w - 54.0f, 9.0f, w - 18.0f, 45.0f);
      draw_top_circle_btn(ov_menu_rc_, IconKind::Menu, 18.0f, ov_top_hover_ == 4);
    }
  }

  // 音源切换栏 + 页内常驻搜索栏（与 macOS ShellSourceBar + ShellSearchFieldView 对齐）
  if (overlay_ == OverlayMode::None) {
    const auto& sb = get_source_bar();
    if (!sb.items.empty()) {
      float bar_r = sb.is_standalone_drop ? 12.0f : 14.0f;
      card_rr(dc, brush, sb.bar_rc, bar_r, theme_.card, theme_.border, 1.0f);
      for (int i = 0; i < static_cast<int>(sb.items.size()); ++i) {
        const auto& item = sb.items[static_cast<size_t>(i)];
        bool hov = (i == source_bar_hover_idx_);
        float item_r = sb.is_standalone_drop ? 12.0f : 10.0f;
        if (item.active) fill_rr(dc, brush, item.rc, item_r, theme_.accent_soft);
        else if (hov) fill_rr(dc, brush, item.rc, item_r, theme_.surface_hover);
        D2D1_COLOR_F fg = item.active ? theme_.accent : (hov ? theme_.text_primary : theme_.text_secondary);
        float text_r = item.has_dropdown ? (item.rc.right - 20.0f) : item.rc.right;
        draw_txt(dc, brush, btn_fmt, {item.rc.left + (item.has_dropdown ? 8.0f : 0.0f), item.rc.top, text_r, item.rc.bottom}, item.label, fg);
        if (item.has_dropdown) {
          draw_txt(dc, brush, btn_fmt, {item.rc.right - 22.0f, item.rc.top, item.rc.right - 6.0f, item.rc.bottom}, L"▾", fg);
        }
      }
    }

    D2D1_RECT_F s_rc = search_bar_rect();
    float sx = s_rc.left;
    card_rr(dc, brush, s_rc, 12.0f, theme_.card, search_focused_ ? theme_.accent : theme_.border, search_focused_ ? 1.5f : 1.0f);
    std::string cur_q = get_search_edit_text();
    if (popup_overlaps_search() && search_bar_fmt_) {
      float right_res = cur_q.empty() ? 38.0f : 72.0f;
      std::wstring disp = cur_q.empty() ? std::wstring(search_placeholder_for_tab(active_tab_)) : utf8_to_wide(cur_q);
      D2D1_COLOR_F col = cur_q.empty() ? theme_.text_secondary : theme_.text_primary;
      draw_txt(dc, brush, search_bar_fmt_.Get(), {s_rc.left + 16.0f, s_rc.top, s_rc.right - right_res, s_rc.bottom}, disp, col);
    }
    if (cur_q.empty()) {
      brush->SetColor(search_focused_ ? theme_.accent : theme_.text_secondary);
      dock_.icons().draw(dc, brush, {s_rc.right - 32.0f, s_rc.top, s_rc.right - 12.0f, s_rc.bottom}, IconKind::Search, 15.0f);
    } else {
      D2D1_RECT_F c_rc = inline_search_clear_rect(w, sx);
      if (search_clear_hover_) fill_rr(dc, brush, c_rc, 12.0f, theme_.surface_hover);
      brush->SetColor(search_clear_hover_ ? theme_.text_primary : theme_.text_secondary);
      dock_.icons().draw(dc, brush, c_rc, IconKind::Close, 13.0f, 1.85f);

      D2D1_RECT_F sub_rc = inline_search_submit_rect(w, sx);
      D2D1_COLOR_F sub_bg = theme_.accent;
      if (search_submit_hover_) {
        sub_bg.r = (std::min)(1.0f, sub_bg.r * 1.08f + 0.06f);
        sub_bg.g = (std::min)(1.0f, sub_bg.g * 1.08f + 0.06f);
        sub_bg.b = (std::min)(1.0f, sub_bg.b * 1.08f + 0.06f);
      }
      fill_rr(dc, brush, sub_rc, 9.0f, sub_bg);
      brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f));
      dock_.icons().draw(dc, brush, sub_rc, IconKind::Return, 14.0f, 2.0f);
    }
  }

  // 芯片栏
  const std::vector<ChipItem>* paint_chips = overlay_ == OverlayMode::None ? &get_chips() : nullptr;
  float total_chip_w = 0.0f;
  if (paint_chips) for (const auto& chip : *paint_chips) total_chip_w += chip_width(chip.label) + 8.0f;
  chip_max_scroll_ = std::max(0.0f, (total_chip_w > 0.0f ? total_chip_w - 8.0f : 0.0f) - (w - 36.0f));
  chip_scroll_x_ = std::clamp(chip_scroll_x_, 0.0f, chip_max_scroll_);
  float cx = 18.0f - chip_scroll_x_;
  dc->PushAxisAlignedClip({18.0f, kChipBarTop - 2.0f, w - 18.0f, kChipBarBot + 2.0f}, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
  if (paint_chips) {
    if (paint_chips->empty() && is_chip_skeleton_active()) {
      D2D1_COLOR_F sk_bg = theme_.card; sk_bg.a *= 0.65f;
      for (float sw : {64.0f, 82.0f, 68.0f, 76.0f, 60.0f}) {
        if (cx + sw >= 18.0f && cx <= w - 18.0f) {
          card_rr(dc, brush, {cx, kChipBarTop, cx + sw, kChipBarBot}, 14.0f, sk_bg, theme_.border, 1.0f);
        }
        cx += sw + 8.0f;
      }
    }
    for (const auto& chip : *paint_chips) {
      float cw = chip_width(chip.label);
      if (cx + cw >= 18.0f && cx <= w - 18.0f) {
        D2D1_COLOR_F bg = chip.selected ? theme_.text_primary : theme_.card;
        D2D1_COLOR_F fg = chip.selected ? theme_.card : theme_.text_secondary;
        draw_pill(dc, brush, btn_fmt, {cx, kChipBarTop, cx + cw, kChipBarBot}, 15.0f, chip.label,
                  bg, fg, chip.selected ? nullptr : &theme_.border, 1.0f);
      }
      cx += cw + 8.0f;
    }
    if (chip_max_scroll_ > 2.0f) {
      float fcy = (kChipBarTop + kChipBarBot) * 0.5f;
      D2D1_COLOR_F solid = theme_.bg, clear = theme_.bg; clear.a = 0.0f;
      if (chip_scroll_x_ > 2.0f) {
        draw_linear_fade(dc, chip_fade_l_, {18.0f, kChipBarTop - 2.0f, 44.0f, kChipBarBot + 2.0f}, {18.0f, fcy}, {44.0f, fcy}, solid, clear);
        if (chip_bar_hover_ > 0) {
          D2D1_RECT_F lrc{18.0f, fcy - 14.0f, 46.0f, fcy + 14.0f};
          card_rr(dc, brush, lrc, 14.0f, chip_bar_hover_ == 2 ? theme_.surface_hover : theme_.card, theme_.border, 1.0f);
          brush->SetColor(theme_.text_primary);
          dock_.icons().draw(dc, brush, lrc, IconKind::Back, 12.0f, 2.0f);
        }
      }
      if (chip_scroll_x_ < chip_max_scroll_ - 2.0f) {
        draw_linear_fade(dc, chip_fade_r_, {w - 44.0f, kChipBarTop - 2.0f, w - 18.0f, kChipBarBot + 2.0f}, {w - 44.0f, fcy}, {w - 18.0f, fcy}, clear, solid);
        if (chip_bar_hover_ > 0) {
          D2D1_RECT_F rrc{w - 46.0f, fcy - 14.0f, w - 18.0f, fcy + 14.0f};
          card_rr(dc, brush, rrc, 14.0f, chip_bar_hover_ == 3 ? theme_.surface_hover : theme_.card, theme_.border, 1.0f);
          brush->SetColor(theme_.text_primary);
          dock_.icons().draw(dc, brush, rrc, IconKind::Forward, 12.0f, 2.0f);
        }
      }
    }
  }
  dc->PopAxisAlignedClip();

  // 主体内容：全窗沉浸播放页（3/2/1 列自适应）或虚拟化曲目列表（底部常驻 Dock）
  if (np_cover_visible()) {
    D2D1_RECT_F rc{18.0f, kTopBarH + 8.0f, w - 18.0f, dock_.bounds().top - 10.0f};
    float rc_w = rc.right - rc.left;
    const TrackItem* cur_tr = player_.current_track();
    bool is_live = cur_tr && cur_tr->kind == "radio";
    bool can_lrc = cur_tr && cur_tr->kind != "radio" && cur_tr->kind != "podcast";
    bool is_wide = (w >= 720.0f);

    auto draw_rounded_cover = [&](D2D1_RECT_F cov_rc) {
      float side = cov_rc.right - cov_rc.left;
      float target_s = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
      if (!np_cover_anim_ && target_s != np_cover_scale_) { np_cover_anim_ = true; SetTimer(hwnd_, kTimerRescan, 16, nullptr); }
      float inset = side * (1.0f - np_cover_scale_) * 0.5f, rad = 22.0f * np_cover_scale_;
      D2D1_RECT_F draw_rc{cov_rc.left + inset, cov_rc.top + inset, cov_rc.right - inset, cov_rc.bottom - inset};
      // 柔和投影
      fill_rr(dc, brush, {draw_rc.left + 2.0f, draw_rc.top + 8.0f, draw_rc.right + 2.0f, draw_rc.bottom + 10.0f},
              rad, D2D1::ColorF(0.0f, 0.0f, 0.0f, theme_.is_dark ? 0.34f : 0.12f));
      ID2D1Bitmap* bmp = nullptr;
      if (cur_tr) {
        std::string pic_key = !player_.active_cover().empty() ? player_.active_cover()
            : (!cur_tr->pic.empty() ? cur_tr->pic : ((cur_tr->kind == "library" && cur_tr->has_cover) ? cur_tr->rid : std::string()));
        bmp = img_cache_.get_or_request(pic_key, cur_tr->kind == "library", true);
      }
      if (bmp) {
        fill_rr(dc, brush, draw_rc, rad, theme_.surface_hover);
        Microsoft::WRL::ComPtr<ID2D1BitmapBrush> bmp_brush;
        if (SUCCEEDED(dc->CreateBitmapBrush(bmp, bmp_brush.GetAddressOf())) && bmp_brush) {
          auto bsz = bmp->GetSize();
          if (bsz.width > 0.0f && bsz.height > 0.0f) {
            bmp_brush->SetTransform(D2D1::Matrix3x2F::Scale((draw_rc.right - draw_rc.left) / bsz.width, (draw_rc.bottom - draw_rc.top) / bsz.height) *
                                    D2D1::Matrix3x2F::Translation(draw_rc.left, draw_rc.top));
            dc->FillRoundedRectangle(D2D1::RoundedRect(draw_rc, rad, rad), bmp_brush.Get());
          }
        } else dc->DrawBitmap(bmp, draw_rc);
      } else {
        draw_cover_placeholder(dc, brush, dock_.icons(), draw_rc, rad, cur_tr ? cur_tr->kind : "", theme_, true);
      }
      stroke_rr(dc, brush, draw_rc, rad, theme_.border, 1.0f);
    };

    auto draw_meta_and_controls = [&](float col_l, float col_r, float top_y, bool show_volume) {
      bool can_dl = cur_tr && summary_.can_write_library() && cur_tr->is_downloadable();
      bool can_del = !can_dl && cur_tr && summary_.can_write_library() && cur_tr->kind == "library" && !cur_tr->local_file().empty();
      float right_edge = col_r;
      auto draw_np_ico = [&](D2D1_RECT_F& out_rc, int hid, IconKind ico, float sz, D2D1_COLOR_F col, bool dis = false) {
        out_rc = {right_edge - 32.0f, top_y + 4.0f, right_edge, top_y + 36.0f};
        right_edge = out_rc.left - 4.0f;
        if (np_hover_btn_ == hid && !dis) fill_rr(dc, brush, out_rc, 16.0f, theme_.surface_hover);
        if (dis) col.a *= 0.38f;
        brush->SetColor(col);
        dock_.icons().draw(dc, brush, out_rc, ico, sz);
      };
      if (cur_tr) {
        bool fav = is_live ? user_store_.is_radio_subscribed(cur_tr->canonical_key(), cur_tr->url) : user_store_.is_favorite(cur_tr->canonical_key());
        draw_np_ico(np_fav_rc_, 3, fav ? IconKind::HeartFill : IconKind::Heart, 17.5f, fav ? theme_.accent : (np_hover_btn_ == 3 ? theme_.text_primary : theme_.text_secondary));
        draw_np_ico(np_info_rc_, 2, IconKind::Info, 17.0f, np_hover_btn_ == 2 ? theme_.text_primary : theme_.text_secondary);
        if (can_dl || can_del) {
          bool dis = can_dl && batch_dl_running_;
          D2D1_COLOR_F col = can_del ? (np_hover_btn_ == 1 ? theme_.danger : theme_.text_secondary)
                                     : ((np_hover_btn_ == 1 && !dis) ? theme_.text_primary : theme_.text_secondary);
          draw_np_ico(np_dl_rc_, 1, can_dl ? IconKind::Download : IconKind::Trash, 16.5f, col, dis);
        }
      }
      float text_r = std::max(col_l + 40.0f, right_edge - 4.0f);
      draw_txt(dc, brush, np_title_fmt_.Get(), {col_l, top_y, text_r, top_y + 26.0f},
               cur_tr ? utf8_to_wide(cur_tr->title) : tr(L"未在播放", L"Not Playing"), theme_.text_primary);
      std::wstring sub_txt = cur_tr
          ? (utf8_to_wide(cur_tr->player_subtitle()) + (player_.is_proxied() ? tr(L" · 代理", L" · Proxy") : L""))
          : tr(L"选择曲目、播客或电台开始聆听", L"Select a track, podcast, or radio station");
      draw_txt(dc, brush, np_sub_fmt_.Get(), {col_l, top_y + 27.0f, text_r, top_y + 46.0f}, sub_txt, theme_.text_secondary);

      std::string tag_key = cur_tr ? (cur_tr->canonical_key() + "|" + std::to_string(static_cast<int>(user_store_.quality)) + "|" + (is_zh() ? "zh" : "en")) : "";
      if (tag_key != cached_tag_key_ || cached_tag_dpi_ != d2d_.dpi()) {
        cached_tag_key_ = tag_key;
        cached_tag_dpi_ = d2d_.dpi();
        cached_tags_.clear();
        if (cur_tr) {
          std::vector<std::wstring> tags;
          if (cur_tr->kind == "radio") {
            tags.push_back(tr(L"网络电台", L"Radio"));
            if (!cur_tr->category.empty()) tags.push_back(utf8_to_wide(cur_tr->category));
            tags.push_back(tr(L"实时直播", L"Live"));
          } else if (cur_tr->kind == "podcast") {
            tags.push_back(tr(L"播客节目", L"Podcast"));
            if (!cur_tr->duration.empty()) tags.push_back(utf8_to_wide(cur_tr->duration));
            if (!cur_tr->feed_name.empty()) tags.push_back(utf8_to_wide(cur_tr->feed_name));
          } else if (cur_tr->kind == "library") {
            tags.push_back(tr(L"本地曲库", L"Local"));
            if (!cur_tr->dir.empty() && cur_tr->dir != ".") tags.push_back(utf8_to_wide(cur_tr->dir));
            if (!cur_tr->codec.empty()) {
              std::string up = cur_tr->codec;
              for (char& ch : up) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
              tags.push_back(utf8_to_wide(up));
            }
          } else {
            tags.push_back(utf8_to_wide(cur_tr->source.empty() ? std::string(tr_u8("音乐", "Music")) : summary_.source_short_name(cur_tr->source)));
            tags.push_back(utf8_to_wide(quality_label(user_store_.quality)));
            if (!cur_tr->vip_tag.empty()) tags.push_back(utf8_to_wide(cur_tr->vip_tag));
          }
          if (tags.size() > 3) tags.resize(3);
          for (const auto& tag : tags) {
            if (tag.empty()) continue;
            float tw = std::clamp(measure_text_w(dw, np_tag_fmt_.Get(), tag, 130.0f, 20.0f, 28.0f) + 16.0f, 34.0f, 128.0f);
            cached_tags_.push_back({tag, tw});
          }
        }
      }
      float cur_y = top_y + 52.0f;
      if (!cached_tags_.empty()) {
        float tx = col_l;
        for (const auto& [tag, cached_tw] : cached_tags_) {
          float tw = cached_tw;
          if (tx + tw > col_r) { tw = col_r - tx; if (tw < 28.0f) break; }
          draw_pill(dc, brush, np_tag_fmt_.Get(), {tx, cur_y, tx + tw, cur_y + 21.0f}, 7.0f, tag, theme_.card, theme_.text_secondary, &theme_.border, 0.75f);
          tx += tw + 6.0f;
        }
        cur_y += 30.0f;
      }

      // 进度条（对标 macOS NowPlayingProgressSection）
      if (is_live) {
        brush->SetColor(theme_.accent);
        dock_.icons().draw(dc, brush, {col_l, cur_y + 2.0f, col_l + 18.0f, cur_y + 20.0f}, IconKind::Radio, 14.0f);
        draw_txt(dc, brush, np_sub_fmt_.Get(), {col_l + 22.0f, cur_y + 2.0f, col_r, cur_y + 22.0f}, tr(L"LIVE 实时直播", L"LIVE"), theme_.accent);
        cur_y += 32.0f;
      } else {
        np_prog_rc_ = {col_l, cur_y, col_r, cur_y + 16.0f};
        float bar_y = cur_y + 8.0f;
        D2D1_COLOR_F trk_c = theme_.border;
        if (!cur_tr) trk_c.a *= 0.5f;
        fill_rr(dc, brush, {col_l, bar_y - 2.0f, col_r, bar_y + 2.0f}, 2.0f, trk_c);
        double dur = player_.duration();
        double ratio = (cur_tr && dur > 0.1) ? std::clamp(player_.position() / dur, 0.0, 1.0) : 0.0;
        float fill_x = col_l + static_cast<float>((col_r - col_l) * ratio);
        if (ratio > 0.0) fill_rr(dc, brush, {col_l, bar_y - 2.0f, fill_x, bar_y + 2.0f}, 2.0f, theme_.accent);
        if (cur_tr && dur > 0.1) {
          float kr = (np_hover_btn_ == 7 || dock_drag_ == DockDragMode::NpSeek) ? 6.0f : 4.5f;
          brush->SetColor(theme_.accent);
          dc->FillEllipse(D2D1::Ellipse({fill_x, bar_y}, kr, kr), brush);
        }
        D2D1_COLOR_F tc = theme_.text_secondary; if (!cur_tr) tc.a *= 0.45f;
        np_tag_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
        draw_txt(dc, brush, np_tag_fmt_.Get(), {col_l, cur_y + 16.0f, col_l + 60.0f, cur_y + 32.0f}, utf8_to_wide(format_time(player_.position())), tc);
        np_tag_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_TRAILING);
        draw_txt(dc, brush, np_tag_fmt_.Get(), {col_r - 60.0f, cur_y + 16.0f, col_r, cur_y + 32.0f}, utf8_to_wide(format_time(dur)), tc);
        np_tag_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        cur_y += 38.0f;
      }

      // 主播控行（Prev / 52px Play-Pause / Next，对标 macOS NowPlayingSheetView）
      {
        float cx = (col_l + col_r) * 0.5f;
        float cy = cur_y + 26.0f;
        bool has_q = !user_store_.queue.empty();
        np_play_rc_ = {cx - 26.0f, cy - 26.0f, cx + 26.0f, cy + 26.0f};
        np_prev_rc_ = {np_play_rc_.left - 24.0f - 42.0f, cy - 21.0f, np_play_rc_.left - 24.0f, cy + 21.0f};
        np_next_rc_ = {np_play_rc_.right + 24.0f, cy - 21.0f, np_play_rc_.right + 24.0f + 42.0f, cy + 21.0f};

        if (has_q && np_hover_btn_ == 4) fill_rr(dc, brush, np_prev_rc_, 21.0f, theme_.surface_hover);
        D2D1_COLOR_F pc = theme_.text_primary; if (!has_q) pc.a *= 0.35f;
        brush->SetColor(pc);
        dock_.icons().draw(dc, brush, np_prev_rc_, IconKind::Prev, 20.0f);

        if (player_.is_buffering()) {
          float t = static_cast<float>(GetTickCount64() % 1200ULL) / 1200.0f;
          float r = 26.0f + t * 10.0f;
          D2D1_COLOR_F ring = theme_.accent; ring.a = 0.58f * (1.0f - t);
          brush->SetColor(ring);
          dc->DrawEllipse(D2D1::Ellipse({cx, cy}, r, r), brush, 2.2f);
        }
        fill_rr(dc, brush, np_play_rc_, 26.0f, theme_.accent);
        if (np_hover_btn_ == 5) {
          fill_rr(dc, brush, np_play_rc_, 26.0f, D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.16f));
        }
        brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f));
        dock_.icons().draw(dc, brush, np_play_rc_, (player_.is_playing() || player_.is_buffering()) ? IconKind::Pause : IconKind::Play, 22.0f);

        if (has_q && np_hover_btn_ == 6) fill_rr(dc, brush, np_next_rc_, 21.0f, theme_.surface_hover);
        D2D1_COLOR_F nc = theme_.text_primary; if (!has_q) nc.a *= 0.35f;
        brush->SetColor(nc);
        dock_.icons().draw(dc, brush, np_next_rc_, IconKind::Next, 20.0f);
        cur_y += 64.0f;
      }

      // 工具网格（3 格电台 / 4 格常规，对标 macOS NowPlayingToolTile）
      int ntiles = is_live ? 3 : 4;
      np_tile_count_ = ntiles;
      float tile_gap = 8.0f;
      float tile_w = (col_r - col_l - tile_gap * static_cast<float>(ntiles - 1)) / static_cast<float>(ntiles);
      IconKind mode_ico = user_store_.play_mode == PlayMode::Single ? IconKind::Repeat1
          : (user_store_.play_mode == PlayMode::Shuffle ? IconKind::Shuffle : (user_store_.play_mode == PlayMode::Order ? IconKind::Order : IconKind::Repeat));
      wchar_t spd_buf[16]{};
      double spd = player_.current_speed();
      if (is_live) wcscpy_s(spd_buf, L"1.0x");
      else if (std::fabs(spd - 1.25) < 0.02) wcscpy_s(spd_buf, L"1.25x");
      else swprintf_s(spd_buf, L"%.1fx", spd);
      int rem = player_.sleep_remaining_secs();
      std::wstring sleep_lbl = tr(L"睡眠定时", L"Sleep");
      if (rem > 0) { wchar_t sbuf[24]{}; swprintf_s(sbuf, L"%02d:%02d", rem / 60, rem % 60); sleep_lbl = sbuf; }

      struct ToolTileSpec { IconKind icon; std::wstring label; bool active; bool disabled; };
      ToolTileSpec tiles[4] = {
          {mode_ico, utf8_to_wide(play_mode_label(user_store_.play_mode)), user_store_.play_mode != PlayMode::List, false},
          {IconKind::Speed, spd_buf, !is_live && std::fabs(spd - 1.0) > 0.05, is_live},
          {IconKind::Sleep, sleep_lbl, rem > 0, false},
          {IconKind::PlaylistAdd, tr(L"加入歌单", L"Playlist"), false, !cur_tr || is_live},
      };
      for (int i = 0; i < ntiles; ++i) {
        float x0 = col_l + static_cast<float>(i) * (tile_w + tile_gap);
        D2D1_RECT_F trc{x0, cur_y, x0 + tile_w, cur_y + 54.0f};
        np_tile_rc_[i] = trc;
        bool hov = (np_hover_btn_ == 10 + i) && !tiles[i].disabled;
        D2D1_COLOR_F bg = tiles[i].active ? theme_.accent_soft : (hov ? theme_.surface_hover : theme_.card);
        if (tiles[i].disabled) bg.a *= 0.55f;
        card_rr(dc, brush, trc, 14.0f, bg, tiles[i].active ? theme_.accent : theme_.border, 1.0f);
        D2D1_COLOR_F fg = tiles[i].active ? theme_.accent : (hov ? theme_.text_primary : theme_.text_secondary);
        if (tiles[i].disabled) fg.a *= 0.38f;
        brush->SetColor(fg);
        dock_.icons().draw(dc, brush, {trc.left, trc.top + 7.0f, trc.right, trc.top + 29.0f}, tiles[i].icon, 16.0f);
        draw_txt(dc, brush, np_tag_fmt_.Get(), {trc.left + 2.0f, trc.top + 30.0f, trc.right - 2.0f, trc.bottom - 5.0f}, tiles[i].label, fg);
      }
      cur_y += 66.0f;

      // 宽屏音量条（对标 macOS NowPlayingSheetView 底部音量条）
      if (show_volume) {
        np_mute_rc_ = {col_l, cur_y, col_l + 28.0f, cur_y + 28.0f};
        if (np_hover_btn_ == 8) fill_rr(dc, brush, np_mute_rc_, 14.0f, theme_.surface_hover);
        brush->SetColor(user_store_.muted() ? theme_.accent : (np_hover_btn_ == 8 ? theme_.text_primary : theme_.text_secondary));
        dock_.icons().draw(dc, brush, np_mute_rc_, user_store_.muted() ? IconKind::VolMute : IconKind::Vol, 16.0f);
        float vl = np_mute_rc_.right + 8.0f, vr = col_r, vy = cur_y + 14.0f;
        np_vol_rc_ = {vl, cur_y + 4.0f, vr, cur_y + 24.0f};
        fill_rr(dc, brush, {vl, vy - 2.0f, vr, vy + 2.0f}, 2.0f, theme_.border);
        float vol_r = static_cast<float>(std::clamp(user_store_.volume, 0.0, 1.0));
        float vx = vl + (vr - vl) * vol_r;
        if (vol_r > 0.0f) fill_rr(dc, brush, {vl, vy - 2.0f, vx, vy + 2.0f}, 2.0f, theme_.accent);
        float kr = (np_hover_btn_ == 9 || dock_drag_ == DockDragMode::NpVolume) ? 5.5f : 4.5f;
        brush->SetColor(theme_.accent);
        dc->FillEllipse(D2D1::Ellipse({vx, vy}, kr, kr), brush);
      }
    };

    auto draw_lyrics_block = [&](D2D1_RECT_F area, bool surface_bg, bool centered) {
      lyric_area_rc_ = area;
      const auto& lrc = player_.lyrics();
      if (lrc.empty()) {
        IconKind ik = IconKind::Music;
        std::wstring etitle = tr(L"未在播放", L"Not Playing");
        std::wstring esub = tr(L"从曲库、发现、播客或电台挑选内容开始聆听", L"Pick a track, podcast, or radio station to start");
        if (cur_tr) {
          if (cur_tr->kind == "radio") {
            ik = IconKind::Radio; etitle = tr(L"网络电台直播中", L"Live Radio Stream");
            esub = cur_tr->category.empty() ? tr(L"实时音频流，无需歌词同步", L"Live audio stream")
                                            : (utf8_to_wide(cur_tr->category) + tr(L" · 实时音频流，无需歌词同步", L" · Live audio stream"));
          } else if (cur_tr->kind == "podcast") {
            ik = IconKind::Podcast; etitle = tr(L"播客收听中", L"Listening to Podcast");
            esub = tr(L"自动记录收听进度，下次打开可断点续播", L"Progress is saved automatically for resume");
          } else {
            etitle = tr(L"暂无同步歌词", L"No synced lyrics");
            esub = !cur_tr->album.empty() ? (tr(L"专辑：", L"Album: ") + utf8_to_wide(cur_tr->album))
                                          : tr(L"纯音乐或当前曲目暂未收录歌词", L"Instrumental or lyrics unavailable");
          }
        }
        float cx = (area.left + area.right) * 0.5f, cy = (area.top + area.bottom) * 0.5f;
        D2D1_RECT_F box_rc{cx - 28.0f, cy - 56.0f, cx + 28.0f, cy};
        card_rr(dc, brush, box_rc, 18.0f, theme_.card, theme_.border, 1.0f);
        brush->SetColor(theme_.text_secondary);
        dock_.icons().draw(dc, brush, box_rc, ik, 22.0f, 1.75f);
        auto draw_ctr = [&](IDWriteTextFormat* f, D2D1_RECT_F r, const std::wstring& s, D2D1_COLOR_F c) {
          f->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER); draw_txt(dc, brush, f, r, s, c); f->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
        };
        draw_ctr(np_title_fmt_.Get(), {area.left + 16.0f, cy + 12.0f, area.right - 16.0f, cy + 38.0f}, etitle, theme_.text_secondary);
        D2D1_COLOR_F sub_c = theme_.text_secondary; sub_c.a *= 0.8f;
        draw_ctr(np_sub_fmt_.Get(), {area.left + 20.0f, cy + 40.0f, area.right - 20.0f, cy + 64.0f}, esub, sub_c);
      } else {
        auto align = centered ? DWRITE_TEXT_ALIGNMENT_CENTER : DWRITE_TEXT_ALIGNMENT_LEADING;
        lrc_fmt_->SetTextAlignment(align);
        lrc_active_fmt_->SetTextAlignment(align);
        int visible_rows = 4, start = compute_lyric_start(area, lrc, nullptr, &visible_rows);
        int end = std::min(static_cast<int>(lrc.size()) - 1, start + visible_rows);
        float y = area.top + 16.0f;
        int cur_lrc = player_.active_lyric_idx();
        for (int i = start; i <= end && y + 34.0f <= area.bottom; ++i) {
          bool hl = (i == cur_lrc), hov = (i == lyric_hover_idx_);
          if (hov && !hl) fill_rr(dc, brush, {area.left + 12.0f, y - 2.0f, area.right - 12.0f, y + 36.0f}, 10.0f, theme_.surface_hover);
          D2D1_COLOR_F col = hl ? theme_.lyric_active : (hov ? theme_.text_primary : theme_.text_secondary);
          if (!hl && !hov) col.a *= (cur_lrc >= 0 && (i == cur_lrc - 1 || i == cur_lrc + 1)) ? 0.7f : 0.4f;
          draw_txt(dc, brush, hl ? lrc_active_fmt_.Get() : lrc_fmt_.Get(), {area.left + 16.0f, y, area.right - 16.0f, y + 34.0f},
                   utf8_to_wide(lrc[static_cast<size_t>(i)].text), col);
          y += 38.0f;
        }
        D2D1_COLOR_F solid = surface_bg ? theme_.card : theme_.bg, clear = solid; clear.a = 0.0f;
        float fade_h = std::min(36.0f, (area.bottom - area.top) * 0.16f);
        if (fade_h > 4.0f) {
          draw_linear_fade(dc, lrc_fade_top_, {area.left, area.top, area.right, area.top + fade_h}, {area.left, area.top}, {area.left, area.top + fade_h}, solid, clear);
          draw_linear_fade(dc, lrc_fade_bot_, {area.left, area.bottom - fade_h, area.right, area.bottom}, {area.left, area.bottom - fade_h}, {area.left, area.bottom}, clear, solid);
        }
      }
    };

    if (is_wide) {
      bool is_3col = np_three_col();
      D2D1_RECT_F qrc = np_queue_card_rect(w, dock_.bounds().top);
      float left_w = (is_3col && can_lrc)
          ? std::clamp(rc_w * 0.28f, 272.0f, 344.0f)
          : std::clamp(rc_w * 0.44f, 300.0f, 380.0f);
      float col_l = rc.left + 12.0f, col_r = rc.left + left_w - 8.0f;
      if (is_3col && !can_lrc) {
        float avail_w = std::max(left_w, qrc.left - 14.0f - rc.left);
        float pad = (avail_w - left_w) * 0.5f;
        col_l = rc.left + pad + 8.0f;
        col_r = col_l + left_w - 16.0f;
      }
      float col_w = col_r - col_l, ah = rc.bottom - rc.top;
      float controls_h = 286.0f;
      float side = std::clamp(std::min(col_w - 8.0f, ah - controls_h - 20.0f), 120.0f, 276.0f);
      float total_h = side + 16.0f + controls_h;
      float start_y = rc.top + std::max(8.0f, (ah - total_h) * 0.5f), cov_x = col_l + (col_w - side) * 0.5f;
      draw_rounded_cover({cov_x, start_y, cov_x + side, start_y + side});
      draw_meta_and_controls(col_l, col_r, start_y + side + 16.0f, true);
      if (is_3col) {
        if (can_lrc) {
          draw_lyrics_block({rc.left + left_w + 14.0f, rc.top, qrc.left - 14.0f, rc.bottom}, false, false);
        }
      } else if (overlay_ == OverlayMode::Lyrics) {
        draw_lyrics_block({rc.left + left_w + 18.0f, rc.top, rc.right - 8.0f, rc.bottom}, false, false);
      }
    } else {
      float col_l = rc.left + 12.0f, col_r = rc.right - 12.0f, controls_h = 256.0f;
      float stage_b = std::max(rc.top + 130.0f, rc.bottom - controls_h);
      np_stage_rc_ = {col_l, rc.top + 4.0f, col_r, stage_b};
      if (!can_lrc && lyrics_in_cover_) lyrics_in_cover_ = false;
      if (lyrics_in_cover_ && can_lrc) {
        card_rr(dc, brush, np_stage_rc_, 18.0f, theme_.card, theme_.border, 1.0f);
        draw_lyrics_block(np_stage_rc_, true, true);
      } else {
        float sw = np_stage_rc_.right - np_stage_rc_.left, sh = np_stage_rc_.bottom - np_stage_rc_.top;
        float side = std::clamp(std::min(sw - 16.0f, sh - 12.0f), 110.0f, 304.0f);
        float cov_x = np_stage_rc_.left + (sw - side) * 0.5f, cov_y = np_stage_rc_.top + (sh - side) * 0.5f;
        D2D1_RECT_F cov_rc{cov_x, cov_y, cov_x + side, cov_y + side};
        draw_rounded_cover(cov_rc);
        if (can_lrc) {
          std::wstring hint = tr(L"词", L"Lyrics");
          float bw = measure_text_w(dw, btn_fmt, hint, 80.0f, 22.0f, 24.0f) + 16.0f;
          D2D1_RECT_F badge{cov_rc.right - bw - 10.0f, cov_rc.bottom - 32.0f, cov_rc.right - 10.0f, cov_rc.bottom - 10.0f};
          fill_rr(dc, brush, badge, 11.0f, D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.48f));
          draw_txt(dc, brush, btn_fmt, badge, hint, D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.94f));
        }
      }
      draw_meta_and_controls(col_l, col_r, stage_b + 10.0f, false);
    }
  } else {
    np_cover_scale_ = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
    np_cover_anim_ = false;
  }

  if (overlay_ == OverlayMode::None || np_queue_visible()) {
    std::string active_key;
    if (auto cur = player_.current_track()) active_key = cur->canonical_key();
    uint64_t now_ms = GetTickCount64();
    bool is_queue = np_queue_visible();
    if (is_queue && w >= 720.0f) {
      D2D1_RECT_F qrc = np_queue_card_rect(w, dock_.bounds().top);
      draw_shadow_card(dc, brush, qrc,
                       18.0f, 18.0f, 4.0f, theme_.is_dark ? 0.34f : 0.12f, theme_);
      size_t qn = user_store_.queue.size();
      int qi = user_store_.queue_index;
      std::wstring q_title = (qn > 0 && qi >= 0 && qi < static_cast<int>(qn))
          ? (tr(L"播放队列 (", L"Queue (") + std::to_wstring(qi + 1) + L"/" + std::to_wstring(qn) + L")")
          : fmt_count_label("播放队列", "Queue", qn);
      draw_txt(dc, brush, np_title_fmt_.Get(), {qrc.left + 16.0f, qrc.top + 10.0f, qrc.right - 16.0f, qrc.top + 40.0f},
               q_title, theme_.text_primary);
    }
    bool show_badge = is_queue || active_tab_ == MainTab::Mine ||
                      (active_tab_ == MainTab::Discover && !search_query_.empty() && active_online_source_.empty() && summary_.online_sources.size() > 1);
    list_.render(dc, dw, img_cache_, theme_, active_key, &vips_, is_queue, show_badge, &user_store_.progress, player_.is_playing() || player_.is_buffering());
    if (overlay_ == OverlayMode::None) {
      bool show_boot_bar = boot_connecting_ && (now_ms - boot_started_ms_ >= 2000);
      bool show_sweep = (scan_bar_delay_ms_ > 0 && now_ms >= scan_bar_delay_ms_) || (now_ms < scan_bar_hide_ms_);
      if (scan_bar_delay_ms_ > 0 && now_ms >= scan_bar_delay_ms_ && !scan_bar_since_ms_) scan_bar_since_ms_ = now_ms;
      if (show_boot_bar || (show_sweep && tab_bar_active(now_ms))) {
        float bar_w = (std::max)(80.0f, w * 0.38f), eased = 0.5f - 0.5f * std::cos((static_cast<float>(now_ms % 1150) / 1150.0f) * 3.14159265f);
        float x0 = -bar_w + (w + bar_w) * eased;
        if (!sweep_brush_.brush || !sweep_brush_.valid || !color_eq(sweep_brush_.c0, theme_.accent)) {
          sweep_brush_.reset();
          D2D1_COLOR_F acc0 = D2D1::ColorF(theme_.accent.r, theme_.accent.g, theme_.accent.b, 0.0f);
          D2D1_GRADIENT_STOP stops[3] = {{0.0f, acc0}, {0.5f, theme_.accent}, {1.0f, acc0}};
          Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> sc;
          if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 3, sc.GetAddressOf())) && sc &&
              SUCCEEDED(dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({0.0f, 52.0f}, {1.0f, 52.0f}), sc.Get(), sweep_brush_.brush.GetAddressOf()))) {
            sweep_brush_.c0 = theme_.accent; sweep_brush_.valid = true;
          }
        }
        if (sweep_brush_.brush) {
          sweep_brush_.brush->SetStartPoint({x0, 52.0f}); sweep_brush_.brush->SetEndPoint({x0 + bar_w, 52.0f});
          dc->FillRectangle({x0, 52.0f, x0 + bar_w, 54.0f}, sweep_brush_.brush.Get());
        }
      }
      bool show_slow = !batch_dl_running_ && toast_msg_.empty() && tab_loading_since_ms_ > 0 && active_tab_ == tab_loading_tab_ && now_ms - tab_loading_since_ms_ >= 5000;
      if (show_slow) {
        float pill_w = 158.0f, x = w * 0.5f - pill_w * 0.5f;
        D2D1_RECT_F bar{x, 10.0f, x + pill_w, 44.0f}, brc{x + pill_w - 60.0f, 14.0f, x + pill_w - 8.0f, 40.0f};
        fill_rr(dc, brush, bar, 17.0f, theme_.surface);
        stroke_rr(dc, brush, bar, 17.0f, theme_.border, 1.0f);
        draw_txt(dc, brush, btn_fmt, {x + 12.0f, 10.0f, brc.left - 6.0f, 44.0f}, tr(L"网络较慢", L"Slow network"), theme_.text_secondary);
        slow_cancel_rc_ = brc;
        draw_pill(dc, brush, btn_fmt, brc, 13.0f, tr(L"取消", L"Cancel"), theme_.surface_hover, theme_.text_primary);
      }
    }
  }

  if (ov_pushed) {
    dc->SetTransform(D2D1::Matrix3x2F::Identity());
    dc->PopLayer();
  }

  if (overlay_ == OverlayMode::None || (overlay_ == OverlayMode::Queue && w < 720.0f)) {
    float dock_top = dock_.bounds().top;
    float fade_top = std::max(kTopBarH, dock_top - 24.0f);
    float fade_bot = std::min(h, dock_top + 14.0f);
    if (fade_bot > fade_top + 1.0f) {
      if (!dock_fade_.brush || !dock_fade_.valid || !color_eq(dock_fade_.c0, theme_.bg)) {
        dock_fade_.reset();
        D2D1_COLOR_F bg0 = D2D1::ColorF(theme_.bg.r, theme_.bg.g, theme_.bg.b, 0.0f);
        D2D1_COLOR_F bg1 = D2D1::ColorF(theme_.bg.r, theme_.bg.g, theme_.bg.b, 1.0f);
        D2D1_GRADIENT_STOP stops[2] = {{0.0f, bg0}, {1.0f, bg1}};
        Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> sc;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 2, sc.GetAddressOf())) && sc &&
            SUCCEEDED(dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({0.0f, 0.0f}, {0.0f, 1.0f}), sc.Get(), dock_fade_.brush.GetAddressOf()))) {
          dock_fade_.c0 = theme_.bg; dock_fade_.valid = true;
        }
      }
      if (dock_fade_.brush) {
        dock_fade_.brush->SetStartPoint({0.0f, fade_top});
        dock_fade_.brush->SetEndPoint({0.0f, fade_bot});
        dc->FillRectangle({0.0f, fade_top, w, fade_bot}, dock_fade_.brush.Get());
      }
    }
    if (h > fade_bot) {
      brush->SetColor(theme_.bg);
      dc->FillRectangle({0.0f, fade_bot, w, h}, brush);
    }
  }

  int active_ov = (overlay_ == OverlayMode::Lyrics && !overlay_closing_) ? 1
                  : ((overlay_ == OverlayMode::Queue && !overlay_closing_) ? 2 : 0);
  dock_.render(dc, dw, img_cache_, theme_, active_tab_, player_, user_store_, dock_hover_action_, active_ov);

  // 搜索历史下拉浮层
  if (overlay_ == OverlayMode::None && search_history_open_) {
    const auto& hist = current_search_history();
    size_t count = std::min<size_t>(hist.size(), 8);
    if (count > 0) {
      D2D1_RECT_F pr = search_history_popup_rect();
      draw_shadow_card(dc, brush, pr, 15.0f, 15.0f, 4.0f, theme_.is_dark ? 0.34f : 0.12f, theme_);
      float ry = pr.top + 6.0f;
      for (size_t i = 0; i < count; ++i) {
        D2D1_RECT_F row_rc{pr.left + 6.0f, ry, pr.right - 6.0f, ry + 34.0f};
        bool row_hov = (static_cast<int>(i) == search_hist_hover_idx_);
        if (row_hov) fill_rr(dc, brush, row_rc, 8.0f, theme_.surface_hover);
        D2D1_RECT_F ico_rc{row_rc.left + 8.0f, row_rc.top, row_rc.left + 26.0f, row_rc.bottom};
        brush->SetColor(theme_.text_secondary);
        dock_.icons().draw(dc, brush, ico_rc, IconKind::Search, 13.0f);
        draw_txt(dc, brush, search_hist_fmt_.Get(), {ico_rc.right + 6.0f, row_rc.top, row_rc.right - 34.0f, row_rc.bottom}, utf8_to_wide(hist[i]), theme_.text_primary);
        D2D1_RECT_F del_rc{row_rc.right - 30.0f, row_rc.top + 4.0f, row_rc.right - 4.0f, row_rc.bottom - 4.0f};
        bool del_hov = row_hov && search_hist_hover_del_;
        if (del_hov) fill_rr(dc, brush, del_rc, 8.0f, theme_.border);
        brush->SetColor(del_hov ? theme_.danger : theme_.text_secondary);
        dock_.icons().draw(dc, brush, del_rc, IconKind::Close, 11.5f, 1.75f);
        ry += 34.0f;
      }
      brush->SetColor(theme_.border);
      dc->DrawLine({pr.left + 12.0f, ry + 4.0f}, {pr.right - 12.0f, ry + 4.0f}, brush, 1.0f);
      ry += 9.0f;
      D2D1_RECT_F clr_rc{pr.left + 6.0f, ry, pr.right - 6.0f, ry + 34.0f};
      if (search_hist_hover_clear_) fill_rr(dc, brush, clr_rc, 8.0f, theme_.surface_hover);
      std::wstring clr_lbl = tr(L"清空历史", L"Clear history");
      D2D1_COLOR_F clr_col = search_hist_hover_clear_ ? theme_.text_primary : theme_.text_secondary;
      float tw = measure_text_w(dw, btn_fmt, clr_lbl, 200.0f, 34.0f, 56.0f);
      float grp_x = (clr_rc.left + clr_rc.right - (14.0f + 5.0f + tw)) * 0.5f;
      brush->SetColor(clr_col);
      dock_.icons().draw(dc, brush, {grp_x, clr_rc.top, grp_x + 14.0f, clr_rc.bottom}, IconKind::Trash, 12.5f);
      draw_txt(dc, brush, btn_fmt, {grp_x + 19.0f, clr_rc.top, grp_x + 19.0f + tw + 4.0f, clr_rc.bottom}, clr_lbl, clr_col);
    }
  }

  // 全局下载进度条（覆盖层时下移避让顶栏 [播放中 | 队列]）
  if (toast_msg_.empty() && batch_dl_running_) {
    std::wstring wt = utf8_to_wide(batch_dl_status_.empty() ? tr_u8("下载中…", "Downloading…") : batch_dl_status_);
    float pill_w = 186.0f, x = w * 0.5f - pill_w * 0.5f;
    float dl_y = (overlay_ == OverlayMode::None) ? 10.0f : 54.0f;
    D2D1_RECT_F bar{x, dl_y, x + pill_w, dl_y + 34.0f}, brc{x + pill_w - 60.0f, dl_y + 4.0f, x + pill_w - 8.0f, dl_y + 30.0f};
    fill_rr(dc, brush, bar, 17.0f, theme_.surface);
    fill_rr(dc, brush, {x + 14.0f, dl_y + 31.5f, x + 14.0f + (pill_w - 28.0f) * std::clamp(batch_dl_progress_, 0.06f, 1.0f), dl_y + 34.0f}, 1.25f, theme_.accent);
    stroke_rr(dc, brush, bar, 17.0f, theme_.border, 1.0f);
    draw_txt(dc, brush, btn_fmt, {x + 12.0f, dl_y, brc.left - 6.0f, dl_y + 34.0f}, wt, theme_.text_primary);
    dl_cancel_rc_ = brc;
    draw_pill(dc, brush, btn_fmt, brc, 13.0f, tr(L"取消", L"Cancel"), theme_.surface_hover, theme_.danger);
  }

  // Toast 提示条
  toast_rc_ = {};
  if (!toast_msg_.empty()) {
    std::wstring wt = utf8_to_wide((toast_until_ms_ == 0 && !exporting_) ? (toast_msg_ + "  ×") : toast_msg_);
    float max_tw = std::min(520.0f, w - 40.0f);
    float tw = std::clamp(measure_text_w(d2d_.dwrite(), btn_fmt, wt, max_tw, 36.0f, static_cast<float>(wt.size()) * 14.0f) + 36.0f, 120.0f, max_tw);
    toast_rc_ = {w * 0.5f - tw * 0.5f, 9.0f, w * 0.5f + tw * 0.5f, 45.0f};
    draw_pill(dc, brush, btn_fmt, toast_rc_, 18.0f, wt, toast_err_ ? theme_.danger : theme_.text_primary, D2D1::ColorF(1.0f, 1.0f, 1.0f));
  }

  paint_popup_menu(dc, brush);

  bool recreated = false;
  d2d_.end_draw(&recreated);
  if (recreated) {
    reset_gradient_brushes(); list_.reset_device_resources(); dock_.reset_device_resources();
    img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
    invalidate(false);
  }
}

void MainWindow::on_mouse_move(float dip_x, float dip_y) {
  last_mouse_x_ = dip_x;
  last_mouse_y_ = dip_y;
  if (popup_menu_.open) { if (popup_menu_mouse_move(dip_x, dip_y)) invalidate(false); return; }
  if (dock_drag_ != DockDragMode::None) {
    if (dock_drag_ == DockDragMode::Seek && player_.duration() > 0.1) {
      player_.seek(dock_.seek_ratio_for_x(dip_x) * player_.duration());
    } else if (dock_drag_ == DockDragMode::Volume) {
      player_.set_volume(dock_.volume_ratio_for_x(dip_x));
    } else if (dock_drag_ == DockDragMode::NpSeek && player_.duration() > 0.1 && np_prog_rc_.right > np_prog_rc_.left + 1.0f) {
      double r = std::clamp<double>((dip_x - np_prog_rc_.left) / (np_prog_rc_.right - np_prog_rc_.left), 0.0, 1.0);
      player_.seek(r * player_.duration());
    } else if (dock_drag_ == DockDragMode::NpVolume && np_vol_rc_.right > np_vol_rc_.left + 1.0f) {
      double r = std::clamp<double>((dip_x - np_vol_rc_.left) / (np_vol_rc_.right - np_vol_rc_.left), 0.0, 1.0);
      player_.set_volume(r);
    }
    invalidate(false); return;
  }
  if (queue_drag_pending_ && np_queue_visible()) {
    if (!queue_drag_active_ && std::fabs(dip_y - queue_drag_start_y_) >= 6.0f) queue_drag_active_ = true;
    if (queue_drag_active_) {
      auto lb = list_.bounds();
      if (dip_y < lb.top + 28.0f) list_.set_scroll_y(list_.scroll_y() - 10.0f);
      else if (dip_y > lb.bottom - 28.0f) list_.set_scroll_y(list_.scroll_y() + 10.0f);
      queue_drag_target_ = list_.insertion_index_at_y(dip_y);
      list_.set_drag_state(queue_drag_from_, queue_drag_target_);
      invalidate(false);
    }
    return;
  }

  TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd_, 0};
  TrackMouseEvent(&tme);

  bool ui_changed = false;
  auto upd = [&](auto& dst, auto val) { if (dst != val) { dst = val; ui_changed = true; } };

  upd(brand_hover_, overlay_ == OverlayMode::None && in_rect(brand_rc_, dip_x, dip_y));
  int ov_hov = in_rect(ov_back_rc_, dip_x, dip_y) ? 1 : (in_rect(ov_seg_playing_rc_, dip_x, dip_y) ? 2 :
               (in_rect(ov_seg_queue_rc_, dip_x, dip_y) ? 3 : (in_rect(ov_menu_rc_, dip_x, dip_y) ? 4 : 0)));
  upd(ov_top_hover_, ov_hov);

  int np_hov = 0;
  if (np_cover_visible()) {
    if (in_rect(np_dl_rc_, dip_x, dip_y)) np_hov = 1;
    else if (in_rect(np_info_rc_, dip_x, dip_y)) np_hov = 2;
    else if (in_rect(np_fav_rc_, dip_x, dip_y)) np_hov = 3;
    else if (in_rect(np_prev_rc_, dip_x, dip_y)) np_hov = 4;
    else if (in_rect(np_play_rc_, dip_x, dip_y)) np_hov = 5;
    else if (in_rect(np_next_rc_, dip_x, dip_y)) np_hov = 6;
    else if (in_rect(np_prog_rc_, dip_x, dip_y)) np_hov = 7;
    else if (in_rect(np_mute_rc_, dip_x, dip_y)) np_hov = 8;
    else if (in_rect(np_vol_rc_, dip_x, dip_y)) np_hov = 9;
    else for (int i = 0; i < np_tile_count_; ++i) if (in_rect(np_tile_rc_[i], dip_x, dip_y)) { np_hov = 10 + i; break; }
  }
  upd(np_hover_btn_, np_hov);

  int lrc_hov = -1;
  if (np_cover_visible() && !player_.lyrics().empty() && in_rect(lyric_area_rc_, dip_x, dip_y) && dip_y >= lyric_area_rc_.top + 16.0f) {
    const auto& lrc = player_.lyrics();
    int idx = compute_lyric_start(lyric_area_rc_, lrc) + static_cast<int>((dip_y - (lyric_area_rc_.top + 16.0f)) / 38.0f);
    if (idx >= 0 && idx < static_cast<int>(lrc.size())) lrc_hov = idx;
  }
  upd(lyric_hover_idx_, lrc_hov);

  int qf_hov = np_queue_visible()
      ? (in_rect(q_filter_all_rc_, dip_x, dip_y) ? 1 : (in_rect(q_filter_unplayed_rc_, dip_x, dip_y) ? 2 : 0)) : 0;
  upd(q_filter_hover_, qf_hov);

  int sb_hov = -1;
  float search_left = 18.0f;
  if (overlay_ == OverlayMode::None) {
    const auto& sb = get_source_bar();
    search_left = sb.right_edge;
    for (int i = 0; i < static_cast<int>(sb.items.size()); ++i) {
      if (in_rect(sb.items[static_cast<size_t>(i)].rc, dip_x, dip_y)) { sb_hov = i; break; }
    }
  }
  upd(source_bar_hover_idx_, sb_hov);

  int cb_hov = 0;
  if (overlay_ == OverlayMode::None && !get_chips().empty() && dip_y >= kChipBarTop - 2.0f && dip_y <= kChipBarBot + 2.0f &&
      dip_x >= 18.0f && dip_x <= d2d_.dip_width() - 18.0f) {
    cb_hov = 1;
    if (chip_max_scroll_ > 2.0f) {
      float fcy = (kChipBarTop + kChipBarBot) * 0.5f;
      if (chip_scroll_x_ > 2.0f && in_rect({18.0f, fcy - 14.0f, 46.0f, fcy + 14.0f}, dip_x, dip_y)) cb_hov = 2;
      else if (chip_scroll_x_ < chip_max_scroll_ - 2.0f && in_rect({d2d_.dip_width() - 46.0f, fcy - 14.0f, d2d_.dip_width() - 18.0f, fcy + 14.0f}, dip_x, dip_y)) cb_hov = 3;
    }
  }
  upd(chip_bar_hover_, cb_hov);

  bool has_search_txt = (overlay_ == OverlayMode::None && !get_search_edit_text().empty());
  upd(search_clear_hover_, has_search_txt && in_rect(inline_search_clear_rect(d2d_.dip_width(), search_left), dip_x, dip_y));
  upd(search_submit_hover_, has_search_txt && in_rect(inline_search_submit_rect(d2d_.dip_width(), search_left), dip_x, dip_y));
  upd(dock_hover_action_, dock_.hit_test(dip_x, dip_y).action);

  SearchHistHit hh;
  if (overlay_ == OverlayMode::None && search_history_open_) {
    size_t count = std::min<size_t>(current_search_history().size(), 8);
    if (count > 0) hh = hit_search_history(search_history_popup_rect(), count, dip_x, dip_y);
  }
  upd(search_hist_hover_idx_, hh.row);
  upd(search_hist_hover_del_, hh.del);
  upd(search_hist_hover_clear_, hh.clear);

  bool allow_list = (overlay_ == OverlayMode::None) || (np_queue_visible() && in_rect(list_.bounds(), dip_x, dip_y));
  if (hh.over || dip_y >= dock_.bounds().top || !allow_list) { if (list_.on_mouse_leave()) ui_changed = true; }
  else if (list_.on_mouse_move(dip_x, dip_y)) ui_changed = true;
  if (ui_changed) invalidate(false);
}

int MainWindow::compute_lyric_start(const D2D1_RECT_F& area, const std::vector<LyricLine>& lrc,
                                    int* max_start_out, int* visible_rows_out) {
  auto cur_tr = player_.current_track();
  std::string cur_key = cur_tr ? cur_tr->canonical_key() : "";
  if (cur_key != last_lyric_track_key_) { last_lyric_track_key_ = cur_key; lyric_scroll_offset_ = 0; lyric_manual_until_ms_ = 0; }
  int visible_rows = std::max(4, static_cast<int>((area.bottom - area.top - 32.0f) / 38.0f));
  int max_start = std::max(0, static_cast<int>(lrc.size()) - visible_rows);
  if (max_start_out) *max_start_out = max_start;
  if (visible_rows_out) *visible_rows_out = visible_rows;
  int auto_start = std::clamp(std::max(0, player_.active_lyric_idx()) - visible_rows / 2, 0, max_start);
  lyric_scroll_offset_ = (GetTickCount64() < lyric_manual_until_ms_) ? std::clamp(lyric_scroll_offset_, 0, max_start) : auto_start;
  return lyric_scroll_offset_;
}

void MainWindow::on_mouse_wheel(short delta) {
  if (overlay_ != OverlayMode::None) {
    if (np_queue_visible() && in_rect(list_.bounds(), last_mouse_x_, last_mouse_y_)) {
      list_.on_wheel(static_cast<float>(delta));
      SetTimer(hwnd_, kTimerInertia, 16, nullptr);
      return;
    }
    if (np_cover_visible()) {
      bool narrow = (d2d_.dip_width() < 720.0f);
      if (narrow && !lyrics_in_cover_) return;
      const auto& lrc = player_.lyrics();
      if (!lrc.empty() && lyric_area_rc_.bottom > lyric_area_rc_.top + 20.0f) {
        int max_start = 0, start = compute_lyric_start(lyric_area_rc_, lrc, &max_start);
        lyric_scroll_offset_ = std::clamp(start + (delta > 0 ? -2 : 2), 0, max_start);
        lyric_manual_until_ms_ = GetTickCount64() + 4000;
        invalidate(false);
      }
      return;
    }
  }
  if (overlay_ == OverlayMode::None && search_history_open_ && !current_search_history().empty()) {
    D2D1_RECT_F pr = search_history_popup_rect();
    if (last_mouse_y_ >= pr.top && last_mouse_y_ <= pr.bottom) return;
  }
  if (overlay_ == OverlayMode::None && last_mouse_y_ >= kChipBarTop - 4.0f && last_mouse_y_ <= kChipBarBot + 4.0f && chip_max_scroll_ > 0.0f) {
    chip_scroll_x_ = std::clamp(chip_scroll_x_ - static_cast<float>(delta) * 0.5f, 0.0f, chip_max_scroll_);
    chip_scroll_target_x_ = chip_scroll_x_;
    chip_scroll_anim_ = false;
    invalidate(false); return;
  }
  list_.on_wheel(static_cast<float>(delta));
  SetTimer(hwnd_, kTimerInertia, 16, nullptr);
}

void MainWindow::on_lbutton_up() {
  if (dock_drag_ != DockDragMode::None) { dock_drag_ = DockDragMode::None; ReleaseCapture(); invalidate(false); return; }
  if (!queue_drag_pending_) return;
  bool was_active = queue_drag_active_;
  int from_disp = queue_drag_from_, target_disp = queue_drag_target_;
  ListHitAction hit_act = queue_drag_hit_action_;
  cancel_queue_drag();
  ReleaseCapture();
  if (!np_queue_visible()) return;
  if (was_active) {
    int real_from = queue_real_index(from_disp), disp_count = static_cast<int>(queue_row_map_.size());
    if (real_from >= 0 && disp_count > 1) {
      int dest_disp = std::clamp(target_disp > from_disp ? (target_disp - 1) : target_disp, 0, disp_count - 1);
      int real_to = queue_real_index(dest_disp);
      if (real_to >= 0 && real_from != real_to && player_.move_queue_item(real_from, real_to)) {
        queue_sort_mode_.clear(); rebuild_queue_list(false);
      }
    }
    invalidate(false);
  } else if (int real_idx = queue_real_index(from_disp); real_idx >= 0) {
    if (hit_act == ListHitAction::PlayCover) {
      if (real_idx == user_store_.queue_index) player_.toggle_play(); else player_.play_index(real_idx);
    } else if (hit_act == ListHitAction::PlayRow) {
      if (real_idx == user_store_.queue_index) {
        if (player_.is_playing() || player_.is_buffering()) open_overlay_lyrics(false); else player_.play();
      } else player_.play_index(real_idx);
    }
  }
}

void MainWindow::on_lbutton_down(float dip_x, float dip_y) {
  float w = d2d_.dip_width();
  if (in_rect(dl_cancel_rc_, dip_x, dip_y)) {
    if (batch_dl_running_) {
      ++batch_dl_seq_; batch_dl_running_ = false; batch_dl_progress_ = 0.0f; batch_dl_status_.clear();
      batch_dl_cancel_->store(true);
      show_toast(tr_u8("已取消下载", "Download cancelled"), false); invalidate(false);
      json::Value out; std::string err; MuzikoBridge::instance().invoke("cancel_downloads", {}, out, err);
    }
    return;
  }
  if (in_rect(slow_cancel_rc_, dip_x, dip_y)) {
    ++req_gen_; set_tab_loading(active_tab_, false);
    board_loading_more_ = false; local_loading_more_ = false; sync_list_footer();
    if (list_.items().empty()) list_.set_empty_state(tr(L"已取消加载", L"Loading cancelled"), L"");
    invalidate(); return;
  }

  // 顶栏按钮命中
  if (overlay_ == OverlayMode::None && in_rect(brand_rc_, dip_x, dip_y)) {
    search_history_open_ = false; if (GetFocus() == search_edit_) SetFocus(hwnd_);
    on_command(kCmdAbout); return;
  }
  if (in_rect(ov_back_rc_, dip_x, dip_y)) { close_overlay(); return; }
  if (in_rect(ov_seg_playing_rc_, dip_x, dip_y)) {
    if (overlay_ == OverlayMode::Lyrics) { if (lyrics_in_cover_) { lyrics_in_cover_ = false; invalidate(false); } }
    else open_overlay_lyrics(false);
    return;
  }
  if (in_rect(ov_seg_queue_rc_, dip_x, dip_y)) { if (overlay_ != OverlayMode::Queue) open_overlay_queue(true); return; }
  if (in_rect(ov_menu_rc_, dip_x, dip_y)) {
    search_history_open_ = false; if (GetFocus() == search_edit_) SetFocus(hwnd_);
    open_header_menu(dip_to_screen(hwnd_, d2d_.dpi(), w - 18.0f, 48.0f)); return;
  }

  // 播客队列筛选芯片命中
  if (np_queue_visible()) {
    if (in_rect(q_filter_all_rc_, dip_x, dip_y) || in_rect(q_filter_unplayed_rc_, dip_x, dip_y)) {
      bool want_unplayed = in_rect(q_filter_unplayed_rc_, dip_x, dip_y);
      if (queue_unplayed_only_ != want_unplayed) { queue_unplayed_only_ = want_unplayed; rebuild_queue_list(false); invalidate(false); }
      return;
    }
  }

  // 搜索历史下拉浮层点击
  if (overlay_ == OverlayMode::None && search_history_open_) {
    const auto& hist = current_search_history();
    size_t count = std::min<size_t>(hist.size(), 8);
    if (count > 0) {
      auto hh = hit_search_history(search_history_popup_rect(), count, dip_x, dip_y);
      if (hh.over) {
        if (hh.row >= 0 && static_cast<size_t>(hh.row) < count) {
          std::string kw = hist[static_cast<size_t>(hh.row)];
          if (hh.del) {
            if (active_tab_ == MainTab::Podcast) user_store_.remove_podcast_history_item(kw);
            else if (active_tab_ == MainTab::Radio) user_store_.remove_radio_history_item(kw);
            else user_store_.remove_search_history_item(kw);
            if (current_search_history().empty()) search_history_open_ = false;
            invalidate(false);
          } else {
            search_history_open_ = false; set_search_edit_text(kw); SetFocus(hwnd_); submit_inline_search(kw);
          }
        } else if (hh.clear) {
          if (active_tab_ == MainTab::Podcast) user_store_.clear_podcast_history();
          else if (active_tab_ == MainTab::Radio) user_store_.clear_radio_history();
          else user_store_.clear_search_history();
          search_history_open_ = false; invalidate(false);
        }
        return;
      }
    }
  }

  // 音源切换栏点击
  if (overlay_ == OverlayMode::None) {
    const auto& sb = get_source_bar();
    for (const auto& item : sb.items) {
      if (in_rect(item.rc, dip_x, dip_y)) {
        search_history_open_ = false;
        if (GetFocus() == search_edit_) SetFocus(hwnd_);
        if (item.has_dropdown && (!item.multi || item.active || dip_x >= item.rc.right - 24.0f)) {
          if (item.on_dropdown) item.on_dropdown(item.rc);
        } else if (item.on_activate) {
          item.on_activate();
        }
        return;
      }
    }
  }

  // 页内搜索栏点击
  if (overlay_ == OverlayMode::None) {
    D2D1_RECT_F s_rc = search_bar_rect();
    if (in_rect(s_rc, dip_x, dip_y)) {
      std::string q = get_search_edit_text();
      float sx = s_rc.left;
      if (!q.empty() && in_rect(inline_search_clear_rect(w, sx), dip_x, dip_y)) {
        clear_inline_search();
      } else if (!q.empty() && in_rect(inline_search_submit_rect(w, sx), dip_x, dip_y)) {
        search_history_open_ = false;
        SetFocus(hwnd_);
        submit_inline_search(q);
      } else {
        focus_search_bar();
      }
      return;
    }
  }
  if (search_history_open_ || GetFocus() == search_edit_) {
    search_history_open_ = false; if (GetFocus() == search_edit_) SetFocus(hwnd_); invalidate(false);
  }

  // 芯片栏点击
  if (overlay_ == OverlayMode::None && dip_y >= kChipBarTop && dip_y <= kChipBarBot && dip_x >= 18.0f && dip_x <= w - 18.0f) {
    if (chip_max_scroll_ > 2.0f && chip_bar_hover_ > 0) {
      float fcy = (kChipBarTop + kChipBarBot) * 0.5f;
      float base_x = chip_scroll_anim_ ? chip_scroll_target_x_ : chip_scroll_x_;
      if (chip_scroll_x_ > 2.0f && in_rect({18.0f, fcy - 14.0f, 46.0f, fcy + 14.0f}, dip_x, dip_y)) {
        chip_scroll_target_x_ = std::clamp(base_x - 220.0f, 0.0f, chip_max_scroll_);
        chip_scroll_anim_ = true;
        SetTimer(hwnd_, kTimerInertia, 16, nullptr);
        return;
      }
      if (chip_scroll_x_ < chip_max_scroll_ - 2.0f && in_rect({w - 46.0f, fcy - 14.0f, w - 18.0f, fcy + 14.0f}, dip_x, dip_y)) {
        chip_scroll_target_x_ = std::clamp(base_x + 220.0f, 0.0f, chip_max_scroll_);
        chip_scroll_anim_ = true;
        SetTimer(hwnd_, kTimerInertia, 16, nullptr);
        return;
      }
    }
    const auto& chips = get_chips();
    if (int idx = hit_test_chip(chips, chip_scroll_x_, dip_x); idx >= 0) {
      auto fn = chips[static_cast<size_t>(idx)].on_click;
      if (fn) fn(dip_x);
      ensure_chip_visible(idx, true);
      return;
    }
  }

  // Dock 栏点击（主浏览页与覆盖层均可见）
  {
    auto dhit = dock_.hit_test(dip_x, dip_y);
    switch (dhit.action) {
      case DockHitAction::TabDiscover: if (overlay_ != OverlayMode::None) close_overlay(true); switch_tab(MainTab::Discover); return;
      case DockHitAction::TabLibrary: if (overlay_ != OverlayMode::None) close_overlay(true); switch_tab(MainTab::Library); return;
      case DockHitAction::TabPodcast: if (overlay_ != OverlayMode::None) close_overlay(true); switch_tab(MainTab::Podcast); return;
      case DockHitAction::TabRadio: if (overlay_ != OverlayMode::None) close_overlay(true); switch_tab(MainTab::Radio); return;
      case DockHitAction::TabMine: if (overlay_ != OverlayMode::None) close_overlay(true); switch_tab(MainTab::Mine); return;
      case DockHitAction::ToggleFav: if (const auto* cur = player_.current_track()) toggle_track_favorite(*cur); return;
      case DockHitAction::Prev: player_.play_previous(); return;
      case DockHitAction::PlayPause: trigger_play_or_fallback(); return;
      case DockHitAction::Next: player_.play_next(false); return;
      case DockHitAction::Seek:
        if (player_.duration() > 0.1) { dock_drag_ = DockDragMode::Seek; SetCapture(hwnd_); player_.seek(dhit.seek_ratio * player_.duration()); }
        return;
      case DockHitAction::OpenNowPlaying: {
        if (overlay_ == OverlayMode::Lyrics || np_three_col()) { close_overlay(); return; }
        const TrackItem* tr_cur = player_.current_track();
        bool has_cover = !player_.active_cover().empty() || (tr_cur && (!tr_cur->pic.empty() || (tr_cur->kind == "library" && tr_cur->has_cover)));
        open_overlay_lyrics(!has_cover);
        return;
      }
      case DockHitAction::ToggleLyrics:
        if ((overlay_ == OverlayMode::Lyrics && (lyrics_in_cover_ || w >= 720.0f)) || np_three_col()) { close_overlay(); return; }
        if (const TrackItem* tr_cur = player_.current_track(); tr_cur && tr_cur->kind != "radio" && tr_cur->kind != "podcast") {
          open_overlay_lyrics(true);
        }
        return;
      case DockHitAction::ToggleQueue:
        if (np_queue_visible()) { close_overlay(); return; }
        open_overlay_queue(true);
        return;
      case DockHitAction::CycleMode: player_.cycle_play_mode(); return;
      case DockHitAction::CycleSpeed: player_.cycle_speed(); return;
      case DockHitAction::CycleSleep: player_.cycle_sleep_timer(); return;
      case DockHitAction::ToggleMute: player_.toggle_mute(); return;
      case DockHitAction::SetVolume: dock_drag_ = DockDragMode::Volume; SetCapture(hwnd_); player_.set_volume(dhit.seek_ratio); return;
      default: break;
    }
  }

  // 沉浸播放页命中（三列或两列队列模式下，落在队列卡片内的点击交由下方列表处理）
  if (np_cover_visible() && !(np_queue_visible() && in_rect(np_queue_card_rect(w, dock_.bounds().top), dip_x, dip_y))) {
    const TrackItem* cur_tr = player_.current_track();
    if (cur_tr) {
      if (in_rect(np_dl_rc_, dip_x, dip_y)) {
        if (summary_.can_write_library()) {
          if (cur_tr->is_downloadable()) { if (!batch_dl_running_) start_batch_download({*cur_tr}); }
          else if (cur_tr->kind == "library" && !cur_tr->local_file().empty()) confirm_delete_local_track(*cur_tr);
        }
        return;
      }
      if (in_rect(np_info_rc_, dip_x, dip_y)) { show_track_info(*cur_tr); return; }
      if (in_rect(np_fav_rc_, dip_x, dip_y)) { toggle_track_favorite(*cur_tr); invalidate(false); return; }
    }
    if (in_rect(np_prog_rc_, dip_x, dip_y) && player_.duration() > 0.1 && np_prog_rc_.right > np_prog_rc_.left + 1.0f) {
      dock_drag_ = DockDragMode::NpSeek; SetCapture(hwnd_);
      double r = std::clamp<double>((dip_x - np_prog_rc_.left) / (np_prog_rc_.right - np_prog_rc_.left), 0.0, 1.0);
      player_.seek(r * player_.duration());
      invalidate(false); return;
    }
    if (in_rect(np_prev_rc_, dip_x, dip_y)) { player_.play_previous(); return; }
    if (in_rect(np_play_rc_, dip_x, dip_y)) { trigger_play_or_fallback(); return; }
    if (in_rect(np_next_rc_, dip_x, dip_y)) { player_.play_next(false); return; }
    if (in_rect(np_mute_rc_, dip_x, dip_y)) { player_.toggle_mute(); invalidate(false); return; }
    if (in_rect(np_vol_rc_, dip_x, dip_y) && np_vol_rc_.right > np_vol_rc_.left + 1.0f) {
      dock_drag_ = DockDragMode::NpVolume; SetCapture(hwnd_);
      double r = std::clamp<double>((dip_x - np_vol_rc_.left) / (np_vol_rc_.right - np_vol_rc_.left), 0.0, 1.0);
      player_.set_volume(r);
      invalidate(false); return;
    }
    if (in_rect(np_tile_rc_[0], dip_x, dip_y)) { player_.cycle_play_mode(); invalidate(false); return; }
    if (in_rect(np_tile_rc_[1], dip_x, dip_y)) { if (!cur_tr || cur_tr->kind != "radio") { player_.cycle_speed(); invalidate(false); } return; }
    if (in_rect(np_tile_rc_[2], dip_x, dip_y)) { player_.cycle_sleep_timer(); last_sleep_rem_secs_ = player_.sleep_remaining_secs(); invalidate(false); return; }
    if (np_tile_count_ >= 4 && in_rect(np_tile_rc_[3], dip_x, dip_y)) {
      if (cur_tr && cur_tr->kind != "radio") open_add_to_playlist_menu(*cur_tr, dip_to_screen(hwnd_, d2d_.dpi(), np_tile_rc_[3].left, np_tile_rc_[3].bottom));
      return;
    }

    auto try_seek_lyric = [&](const D2D1_RECT_F& area) -> bool {
      const auto& lrc = player_.lyrics();
      if (lrc.empty() || dip_y < area.top + 16.0f || dip_y > area.bottom) return false;
      int idx = compute_lyric_start(area, lrc) + static_cast<int>((dip_y - (area.top + 16.0f)) / 38.0f);
      if (idx < 0 || idx >= static_cast<int>(lrc.size())) return false;
      lyric_manual_until_ms_ = 0; player_.seek(lrc[static_cast<size_t>(idx)].time_sec);
      return true;
    };
    if (w >= 720.0f) {
      if (in_rect(lyric_area_rc_, dip_x, dip_y)) try_seek_lyric(lyric_area_rc_);
    } else if (in_rect(np_stage_rc_, dip_x, dip_y)) {
      if (!lyrics_in_cover_) {
        if (cur_tr && cur_tr->kind != "radio" && cur_tr->kind != "podcast") { lyrics_in_cover_ = true; invalidate(false); }
      } else if (!try_seek_lyric(np_stage_rc_)) {
        lyrics_in_cover_ = false; invalidate(false);
      }
    }
    return;
  }

  // 列表点击（忽略 Dock 区域及以下，防止穿透误点）
  if (dip_y >= dock_.bounds().top) return;
  if (np_queue_visible() && !in_rect(list_.bounds(), dip_x, dip_y)) return;
  auto lhit = list_.hit_test(dip_x, dip_y);
  if (lhit.action == ListHitAction::EmptyAction) {
    if (list_.has_error()) {
      if (!summary_.remote_error.empty() || summary_.sources.empty()) bootstrap_health();
      else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && !active_cloud_source_.empty()) {
        cloud_playlists_.erase(active_cloud_source_); cloud_errors_.erase(active_cloud_source_);
        load_cloud_playlists(active_cloud_source_, true);
      } else reload_current_tab();
    } else if (active_tab_ == MainTab::Library && overlay_ == OverlayMode::None) on_command(kCmdPickMusicDir);
    else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && !active_cloud_source_.empty()) {
      load_cloud_playlists(active_cloud_source_, true);
    }
    return;
  }
  if (lhit.action == ListHitAction::FooterAction && overlay_ == OverlayMode::None) {
    if (active_tab_ == MainTab::Library) load_more_library();
    else if (active_tab_ == MainTab::Discover) load_more_board();
    return;
  }
  if (lhit.index < 0 || lhit.index >= static_cast<int>(list_.items().size())) return;
  if (np_queue_visible()) {
    if (lhit.action == ListHitAction::RowAction) { remove_queue_item_at(queue_real_index(lhit.index)); return; }
    if (lhit.action == ListHitAction::DragHandle || lhit.action == ListHitAction::PlayCover || lhit.action == ListHitAction::PlayRow) {
      queue_drag_pending_ = true; queue_drag_active_ = (lhit.action == ListHitAction::DragHandle);
      queue_drag_from_ = lhit.index; queue_drag_target_ = lhit.index; queue_drag_start_y_ = dip_y; queue_drag_hit_action_ = lhit.action;
      SetCapture(hwnd_);
      if (queue_drag_active_) { list_.set_drag_state(queue_drag_from_, queue_drag_target_); invalidate(false); }
    }
    return;
  }
  const TrackItem& t = list_.items()[static_cast<size_t>(lhit.index)];
  if (lhit.action == ListHitAction::RowAction) { on_rbutton_up(dip_x, dip_y, true); return; }
  if (lhit.action == ListHitAction::PlayCover || lhit.action == ListHitAction::PlayRow) {
    bool open_q = (lhit.action == ListHitAction::PlayRow);
    if (t.kind == "podcast_feed") { open_podcast_feed(track_to_podcast_feed(t), open_q); return; }
    if (t.kind == "playlist") { open_collection_item(t, open_q); return; }
    auto cur = player_.current_track();
    bool is_cur = cur && cur->canonical_key() == t.canonical_key();
    if (!open_q) {
      if (is_cur) player_.toggle_play();
      else if (t.kind == "radio") { clear_queue_context(); player_.play_list({t}, 0); }
      else if (player_.play_insert_next(t)) active_queue_title_.clear();
    } else if (is_cur) {
      if (player_.is_playing() || player_.is_buffering()) open_overlay_lyrics(false); else player_.play();
    } else {
      play_list_row(lhit.index);
    }
  }
}

void MainWindow::copy_to_clipboard(const std::string& utf8) {
  if (utf8.empty() || !OpenClipboard(hwnd_)) return;
  std::wstring w = utf8_to_wide(utf8);
  EmptyClipboard();
  if (HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, (w.size() + 1) * sizeof(wchar_t))) {
    if (void* dst = GlobalLock(hmem)) {
      wcscpy_s(static_cast<wchar_t*>(dst), w.size() + 1, w.c_str());
      GlobalUnlock(hmem);
      SetClipboardData(CF_UNICODETEXT, hmem);
    } else GlobalFree(hmem);
  }
  CloseClipboard();
  show_toast(tr_u8("已复制", "Copied"), false);
}

void MainWindow::show_track_info(const TrackItem& t) {
  dialogs::TrackInfoOptions opts;
  const TrackItem* cur = player_.current_track();
  opts.playback_url = t.url;
  opts.is_proxied = cur && cur->canonical_key() == t.canonical_key() && player_.is_proxied();
  opts.has_quality = (t.kind == "online");
  opts.quality = user_store_.quality;
  opts.on_copy = [this](const std::string& s) { copy_to_clipboard(s); };
  dialogs::show_track_info(hwnd_, t, opts);
}

void MainWindow::on_rbutton_up(float dip_x, float dip_y, bool align_right) {
  if (overlay_ != OverlayMode::None && !(np_queue_visible() && in_rect(list_.bounds(), dip_x, dip_y))) return;
  if (dip_y >= dock_.bounds().top) return;
  if (overlay_ == OverlayMode::None) {
    if (dip_y < list_.bounds().top) return;
    if (search_history_open_ && !current_search_history().empty() && in_rect(search_history_popup_rect(), dip_x, dip_y)) return;
  }
  auto lhit = list_.hit_test(dip_x, dip_y);
  if (lhit.index < 0 || lhit.index >= static_cast<int>(list_.items().size())) return;
  const TrackItem t = list_.items()[static_cast<size_t>(lhit.index)];
  int hit_idx = lhit.index;
  POINT pt{}; GetCursorPos(&pt);
  std::vector<PopupMenuItem> items;
  auto add = [&](std::wstring lbl, std::function<void()> fn, IconKind icon = IconKind::Count, bool danger = false) {
    menu_add(items, std::move(lbl), std::move(fn), false, false, danger, L"", false, icon);
  };

  if (t.kind == "podcast_feed") {
    bool sub = user_store_.is_podcast_subscribed(t.url);
    PodcastFeed feed = track_to_podcast_feed(t);
    add(tr(L"立即播放", L"Play Now"), [this, feed]() { open_podcast_feed(feed, false); }, IconKind::Play);
    if (summary_.can_write_library()) {
      add(tr(L"下载频道", L"Download Show"), [this, feed]() {
        run_bg_task([this, fid = feed.id, furl = feed.url]() -> std::function<void()> {
          MuzikoClient cli; PodcastFeed dummy; std::vector<TrackItem> eps; std::string err;
          cli.fetch_podcast_episodes(fid, furl, dummy, eps, err);
          return [this, eps = std::move(eps), err]() mutable {
            if (!err.empty() || eps.empty()) show_toast(err.empty() ? tr_u8("该播客暂无内容", "No episodes available") : err, !err.empty());
            else start_batch_download(std::move(eps));
          };
        });
      }, IconKind::Download);
    }
    add(sub ? tr(L"取消订阅", L"Unfollow") : tr(L"订阅频道", L"Follow"), [this, feed]() {
      bool added = user_store_.toggle_podcast_sub(feed);
      show_toast((added ? std::string(tr_u8("已订阅：", "Followed: ")) : std::string(tr_u8("已取消订阅：", "Unfollowed: "))) + feed.name, false);
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast) load_mine(); else invalidate();
    }, sub ? IconKind::HeartFill : IconKind::Heart);
    if (!t.url.empty()) add(tr(L"复制链接", L"Copy Link"), [this, url = t.url]() { copy_to_clipboard(url); }, IconKind::ArrowUpRight);
    open_popup_menu(pt, align_right, std::move(items));
    return;
  }

  if (t.kind == "playlist") {
    bool is_libdir = (t.source == "_libdir"), is_local = (t.source == "_local"), is_online_pl = !is_local && !is_libdir;
    std::optional<PlaylistInfo> local_pl;
    if (is_local) for (const auto& p : user_store_.playlists) if (p.id == t.rid) { local_pl = p; break; }
    add(tr(L"立即播放", L"Play Now"), [this, t]() { open_collection_item(t, false); }, IconKind::Play);
    if (is_libdir && !summary_.is_remote() && !summary_.root_dir.empty())
      add(tr(L"打开目录", L"Open Folder"), [this, rid = t.rid]() { open_local_folder(hwnd_, summary_.root_dir, rid); }, IconKind::Folder);
    bool has_dl = !is_libdir && summary_.can_write_library() &&
        (!is_local || (local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.is_downloadable(); })));
    if (has_dl) {
      add(tr(L"下载歌单", L"Download Playlist"), [this, t, local_pl]() {
        std::string dl_dir = std::string(tr_u8("歌单/", "Playlists/")) + (local_pl ? local_pl->name : t.title);
        if (local_pl) { start_batch_download(local_pl->items, dl_dir); return; }
        run_bg_task([this, src = t.source, id = t.rid, dl_dir]() -> std::function<void()> {
          MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
          bool ok = cli.fetch_online_playlist_detail(src, id, "", 500, 0, pl, tracks, err);
          return [this, ok, tracks = std::move(tracks), err, dl_dir]() mutable {
            if (!ok || tracks.empty()) show_toast(err.empty() ? tr_u8("该歌单暂无曲目", "No tracks in playlist") : err, !err.empty());
            else start_batch_download(tracks, dl_dir);
          };
        });
      }, IconKind::Download);
    }
    if (is_online_pl) {
      add(tr(L"存为歌单", L"Save as Playlist"), [this, t]() {
        show_toast(tr_u8("正在存为歌单…", "Saving playlist…"));
        run_bg_task([this, src = t.source, id = t.rid, fb = t.title]() -> std::function<void()> {
          MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
          bool ok = cli.fetch_online_playlist_detail(src, id, "", 500, 0, pl, tracks, err);
          std::string name = !fb.empty() ? fb : (!pl.title.empty() ? pl.title : tr_u8("自建歌单", "Playlist"));
          return [this, ok, name, tracks = std::move(tracks), err]() mutable {
            if (!ok || tracks.empty()) { show_toast(err.empty() ? tr_u8("该歌单暂无曲目", "No tracks in playlist") : err, !err.empty()); return; }
            std::string pid = user_store_.create_playlist(name);
            if (pid.empty()) { show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true); return; }
            user_store_.add_tracks_to_playlist(pid, tracks);
            if (active_tab_ == MainTab::Mine) load_mine(); else invalidate(true);
            show_toast(std::string(tr_u8("已存为歌单「", "Saved as playlist \"")) + name + tr_u8("」（", "\" (") + std::to_string(tracks.size()) + tr_u8(" 首）", " tracks)"));
          };
        });
      }, IconKind::PlaylistAdd);
    }
    auto exp_srcs = exportable_playlist_sources();
    if (is_online_pl) exp_srcs.erase(std::remove(exp_srcs.begin(), exp_srcs.end(), t.source), exp_srcs.end());
    bool can_push = !exporting_ && !exp_srcs.empty() &&
        ((local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; })) ||
         (is_libdir && !is_podcast_dir(t.rid)) || is_online_pl);
    if (can_push) {
      menu_sep(items);
      for (const auto& src : exp_srcs) {
        add(utf8_to_wide(std::string(tr_u8("推至", "Push to ")) + provider_short_name(src)), [this, src, is_libdir, local_pl, t]() {
          if (is_libdir) export_playlist_async(src, "", {}, t.rid);
          else if (local_pl) export_playlist_async(src, local_pl->name, local_pl->items, "");
          else export_playlist_async(src, t.title, {}, "", t.source, t.rid);
        }, IconKind::ArrowUpRight);
      }
    }
    if (local_pl) {
      menu_sep(items);
      add(tr(L"重新命名", L"Rename"), [this, local_pl]() {
        std::string next_name;
        if (dialogs::prompt_text(hwnd_, tr(L"重新命名歌单", L"Rename Playlist"), L"", local_pl->name, false, next_name, false, tr(L"歌单名称", L"Playlist name")) && !next_name.empty()) {
          if (!user_store_.rename_playlist(local_pl->id, next_name)) show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true);
          else load_mine();
        }
      }, IconKind::Pencil);
      add(tr(L"删除歌单", L"Delete"), [this, local_pl]() {
        if (dialogs::confirm_action(hwnd_, tr(L"删除歌单", L"Delete Playlist"), utf8_to_wide(std::string(tr_u8("确定删除歌单「", "Delete playlist \"")) + local_pl->name + tr_u8("」吗？", "\"?")))) {
          user_store_.delete_playlist(local_pl->id); load_mine();
        }
      }, IconKind::Trash, true);
    }
    open_popup_menu(pt, align_right, std::move(items));
    return;
  }

  bool is_radio = (t.kind == "radio");
  bool fav = is_radio ? user_store_.is_radio_subscribed(t.canonical_key(), t.url) : user_store_.is_favorite(t.canonical_key());
  add(tr(L"立即播放", L"Play Now"), [this, hit_idx]() { play_list_row(hit_idx); }, IconKind::Play);
  if (!np_queue_visible() && !is_radio)
    add(tr(L"下一首播", L"Play Next"), [this, t]() { if (player_.enqueue_next(t)) active_queue_title_.clear(); invalidate(); }, IconKind::Plus);
  add(fav ? tr(L"取消收藏", L"Unfavorite") : (is_radio ? tr(L"收藏电台", L"Favorite") : tr(L"加入收藏", L"Favorite")), [this, t]() { toggle_track_favorite(t); }, fav ? IconKind::HeartFill : IconKind::Heart);
  if (!is_radio) add(tr(L"加入歌单", L"Add to Playlist"), [this, t, pt]() { open_add_to_playlist_menu(t, pt); }, IconKind::PlaylistAdd);
  if (summary_.can_write_library() && t.is_downloadable())
    add(t.kind == "podcast" ? tr(L"下载单集", L"Download") : tr(L"下载歌曲", L"Download"), [this, t]() { start_batch_download({t}); }, IconKind::Download);
  menu_sep(items);
  add(tr(L"曲目详情", L"Track Info"), [this, t]() { show_track_info(t); }, IconKind::Info);
  if (t.kind == "library" && !summary_.is_remote() && !summary_.root_dir.empty() && !t.local_file().empty()) {
    add(tr(L"打开目录", L"Open Folder"), [this, t]() {
      std::string p = summary_.root_dir;
      if (!p.empty() && p.back() != '\\' && p.back() != '/') p += '\\';
      p += t.local_file();
      std::replace(p.begin(), p.end(), '/', '\\');
      std::wstring args = L"/select,\"" + utf8_to_wide(p) + L"\"";
      ShellExecuteW(nullptr, L"open", L"explorer.exe", args.c_str(), nullptr, SW_SHOWNORMAL);
    }, IconKind::Folder);
  }
  if (np_queue_visible()) {
    menu_sep(items);
    add(tr(L"移出队列", L"Remove from Queue"), [this, hit_idx]() { remove_queue_item_at(queue_real_index(hit_idx)); }, IconKind::Trash, true);
  } else if (summary_.can_write_library() && t.kind == "library" && !t.local_file().empty()) {
    menu_sep(items);
    add(tr(L"删除曲目", L"Delete Track"), [this, t]() { confirm_delete_local_track(t); }, IconKind::Trash, true);
  }
  open_popup_menu(pt, align_right, std::move(items));
}

void MainWindow::open_popup_menu(POINT screen_pt, bool align_right, std::vector<PopupMenuItem> items) {
  if (items.empty() || !hwnd_) { close_popup_menu(); return; }
  POINT client_pt = screen_pt; ScreenToClient(hwnd_, &client_pt);
  float scale = 96.0f / d2d_.dpi(), ax = static_cast<float>(client_pt.x) * scale, ay = static_cast<float>(client_pt.y) * scale;
  float win_w = d2d_.dip_width(), win_h = d2d_.dip_height(), max_lbl_w = 120.0f;
  IDWriteFactory1* dw = d2d_.dwrite();
  if (dw && ensure_paint_resources() && menu_fmt_) {
    bool any_leading = std::any_of(items.begin(), items.end(), [](const auto& it) {
      return it.checked || it.icon != IconKind::Count;
    });
    float pad_w = any_leading ? 56.0f : 36.0f;
    for (const auto& it : items) {
      if (it.is_separator) continue;
      float extra = (it.badge.empty() ? 0.0f : (static_cast<float>(it.badge.size()) * 8.0f + 22.0f)) + (it.show_dot ? 14.0f : 0.0f);
      max_lbl_w = std::max(max_lbl_w, measure_text_w(dw, menu_fmt_.Get(), it.label, 320.0f, 32.0f, 0.0f) + pad_w + extra);
    }
  }
  float menu_w = std::clamp(max_lbl_w, 164.0f, std::min(300.0f, std::max(164.0f, win_w - 16.0f)));
  float total_h = kMenuPadY * 2.0f;
  for (const auto& it : items) total_h += it.is_separator ? kMenuSepH : kMenuItemH;
  float menu_h = std::min(total_h, std::max(120.0f, win_h - 24.0f));
  float left = std::clamp(align_right ? (ax - menu_w) : ax, 8.0f, std::max(8.0f, win_w - 8.0f - menu_w));
  float top = ay;
  if (top + menu_h > win_h - 8.0f) top = (ay - menu_h >= 8.0f) ? (ay - menu_h) : (win_h - 8.0f - menu_h);
  top = std::max(8.0f, top);
  popup_menu_ = {true, D2D1::RectF(left, top, left + menu_w, top + menu_h), std::move(items), -1, 0.0f, std::max(0.0f, total_h - menu_h)};
  sync_search_edit_layout();
  invalidate(false);
}

void MainWindow::close_popup_menu() {
  if (!popup_menu_.open) return;
  popup_menu_ = {};
  sync_search_edit_layout();
}

bool MainWindow::popup_menu_mouse_move(float dip_x, float dip_y) {
  if (!popup_menu_.open) return false;
  int next_hov = hit_popup_item(popup_menu_.rect, popup_menu_.scroll_y, popup_menu_.items, dip_x, dip_y);
  if (next_hov == popup_menu_.hover_idx) return false;
  popup_menu_.hover_idx = next_hov;
  return true;
}

bool MainWindow::popup_menu_wheel(short delta) {
  if (!popup_menu_.open) return false;
  if (popup_menu_.max_scroll > 0.0f) {
    popup_menu_.scroll_y = std::clamp(popup_menu_.scroll_y - static_cast<float>(delta) * 0.45f, 0.0f, popup_menu_.max_scroll);
    invalidate(false);
  }
  return true;
}

bool MainWindow::popup_menu_lbutton_down(float dip_x, float dip_y) {
  if (!popup_menu_.open) return false;
  if (!in_rect(popup_menu_.rect, dip_x, dip_y)) { close_popup_menu(); invalidate(false); return true; }
  if (int idx = hit_popup_item(popup_menu_.rect, popup_menu_.scroll_y, popup_menu_.items, dip_x, dip_y); idx >= 0) {
    auto fn = popup_menu_.items[static_cast<size_t>(idx)].on_click;
    close_popup_menu(); invalidate(false);
    if (fn) fn();
  }
  return true;
}

void MainWindow::paint_popup_menu(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush) {
  if (!popup_menu_.open || popup_menu_.items.empty() || !menu_fmt_) return;
  const D2D1_RECT_F& pr = popup_menu_.rect;
  draw_shadow_card(dc, brush, pr, 12.0f, 13.0f, 5.0f, theme_.is_dark ? 0.42f : 0.14f, theme_);
  dc->PushAxisAlignedClip({pr.left + 1.0f, pr.top + 2.0f, pr.right - 1.0f, pr.bottom - 2.0f}, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
  float y = pr.top + kMenuPadY - popup_menu_.scroll_y;
  bool any_leading = std::any_of(popup_menu_.items.begin(), popup_menu_.items.end(),
                                 [](const auto& it) { return it.checked || it.icon != IconKind::Count; });
  for (int i = 0; i < static_cast<int>(popup_menu_.items.size()); ++i) {
    const auto& it = popup_menu_.items[static_cast<size_t>(i)];
    float ih = it.is_separator ? kMenuSepH : kMenuItemH;
    if (y + ih >= pr.top && y <= pr.bottom) {
      if (it.is_separator) {
        brush->SetColor(theme_.border);
        float ly = y + kMenuSepH * 0.5f;
        dc->DrawLine({pr.left + 12.0f, ly}, {pr.right - 12.0f, ly}, brush, 1.0f);
      } else {
        D2D1_RECT_F row_rc{pr.left + 6.0f, y + 1.0f, pr.right - 6.0f, y + kMenuItemH - 1.0f};
        bool hovered = (i == popup_menu_.hover_idx && !it.disabled);
        if (hovered) fill_rr(dc, brush, row_rc, 7.0f, theme_.surface_hover);
        float text_l = row_rc.left + (any_leading ? 32.0f : 12.0f), text_r = row_rc.right - 10.0f;
        D2D1_COLOR_F fg = it.is_danger ? theme_.danger : (it.checked ? theme_.accent : theme_.text_primary);
        if (it.disabled) fg.a *= 0.38f;
        D2D1_RECT_F lead_rc{row_rc.left + 8.0f, row_rc.top, row_rc.left + 26.0f, row_rc.bottom};
        if (it.checked) {
          brush->SetColor(fg);
          dock_.icons().draw(dc, brush, lead_rc, IconKind::Check, 14.0f, 2.0f);
        } else if (it.icon != IconKind::Count) {
          D2D1_COLOR_F ico_col = it.is_danger ? theme_.danger : (hovered ? theme_.text_primary : theme_.text_secondary);
          if (it.disabled) ico_col.a *= 0.38f;
          brush->SetColor(ico_col);
          dock_.icons().draw(dc, brush, lead_rc, it.icon, 14.5f, 1.75f);
        }
        if (!it.badge.empty()) {
          float bw = std::clamp(static_cast<float>(it.badge.size()) * 8.0f + 12.0f, 26.0f, 64.0f);
          D2D1_RECT_F brc{row_rc.right - 8.0f - bw, row_rc.top + 6.0f, row_rc.right - 8.0f, row_rc.bottom - 6.0f};
          draw_pill(dc, brush, np_tag_fmt_.Get(), brc, 5.0f, it.badge, theme_.surface_hover, theme_.text_secondary);
          text_r = brc.left - 6.0f;
        }
        if (it.show_dot) {
          brush->SetColor(theme_.accent);
          dc->FillEllipse(D2D1::Ellipse({text_r - 5.0f, (row_rc.top + row_rc.bottom) * 0.5f}, 3.5f, 3.5f), brush);
          text_r -= 14.0f;
        }
        draw_txt(dc, brush, menu_fmt_.Get(), {text_l, row_rc.top, std::max(text_l + 10.0f, text_r), row_rc.bottom}, it.label, fg);
      }
    }
    y += ih;
  }
  if (popup_menu_.max_scroll > 1.0f) {
    float view_h = pr.bottom - pr.top, total_h = view_h + popup_menu_.max_scroll;
    float thumb_h = std::max(24.0f, view_h * (view_h / total_h));
    float thumb_y = pr.top + 4.0f + (popup_menu_.scroll_y / popup_menu_.max_scroll) * (view_h - 8.0f - thumb_h);
    fill_rr(dc, brush, {pr.right - 5.0f, thumb_y, pr.right - 2.0f, thumb_y + thumb_h}, 1.5f, theme_.border);
  }
  dc->PopAxisAlignedClip();
}

}  // namespace muziko
