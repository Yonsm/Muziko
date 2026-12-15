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

bool MainWindow::ensure_paint_resources() {
  ID2D1DeviceContext* dc = d2d_.dc();
  IDWriteFactory1* dw = d2d_.dwrite();
  if (!dc || !dw) return false;
  uint32_t gen = d2d_.device_generation();
  if (!brush_ || paint_res_gen_ != gen) {
    brush_.Reset();
    if (FAILED(dc->CreateSolidColorBrush(theme_.text_primary, brush_.GetAddressOf())) || !brush_) {
      return false;
    }
    paint_res_gen_ = gen;
  }
  if (!title_fmt_) {
    if (FAILED(dw->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_BOLD,
                                    DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                    16.0f, L"zh-CN", title_fmt_.GetAddressOf())) || !title_fmt_) {
      return false;
    }
    title_fmt_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  }
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_MEDIUM, 12.5f, true, false, btn_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_MEDIUM, 19.0f, true, true, lrc_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_SEMI_BOLD, 21.0f, true, true, lrc_active_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, search_hist_fmt_)) return false;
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
      last_active_chip_tab_ = active_tab_;
      last_active_chip_idx_ = active_idx;
      last_active_chip_label_ = active_label;
      if (active_idx >= 0) ensure_chip_visible(active_idx);
    }
  }
  return cached_chips_;
}

void MainWindow::ensure_chip_visible(int idx) {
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
  if (chip_max_scroll_ <= 0.0f) return;
  if (target_l - 12.0f < chip_scroll_x_) chip_scroll_x_ = std::clamp(target_l - 12.0f, 0.0f, chip_max_scroll_);
  else if (target_r + 12.0f > chip_scroll_x_ + vis_w) chip_scroll_x_ = std::clamp(target_r + 12.0f - vis_w, 0.0f, chip_max_scroll_);
}

std::vector<MainWindow::ChipItem> MainWindow::build_chips() {
  std::vector<ChipItem> chips;
  auto menu_pt = [this](float dip_x) {
    POINT pt{static_cast<LONG>(dip_x * d2d_.dpi() / 96.0f), static_cast<LONG>((kChipBarBot + 4.0f) * d2d_.dpi() / 96.0f)};
    ClientToScreen(hwnd_, &pt);
    return pt;
  };
  if (active_tab_ == MainTab::Discover) {
    auto load_board = [this](const std::string& bid, bool clear_query) {
      active_board_id_ = bid;
      if (clear_query) {
        search_query_.clear();
        tab_queries_[static_cast<size_t>(MainTab::Discover)].clear();
        set_search_edit_text("");
      }
      board_offset_ = 0;
      board_has_more_ = true;
      board_loading_more_ = false;
      sync_list_footer();
      tab_loaded(MainTab::Discover) = false;
      set_tab_loading(MainTab::Discover, true);
      invalidate();
      uint32_t gen = ++req_gen_;
      run_bg_task([this, gen, bid]() -> std::function<void()> {
        MuzikoClient cli;
        std::vector<TrackItem> items;
        bool has_more = false;
        std::string err;
        cli.fetch_board_tracks(bid, 30, 0, items, has_more, err);
        return [this, gen, has_more, items = std::move(items), err]() mutable {
          if (gen != req_gen_) return;
          set_tab_loading(MainTab::Discover, false);
          list_.set_error((!err.empty() && items.empty()) ? err : "");
          if (!err.empty() && !items.empty()) show_toast(err, true);
          board_offset_ = static_cast<int>(items.size());
          board_has_more_ = has_more && board_offset_ < 500;
          discover_tracks_ = std::move(items);
          tab_loaded(MainTab::Discover) = err.empty() || !discover_tracks_.empty();
          set_list_items(discover_tracks_);
          invalidate();
        };
      });
    };
    if (summary_.online_sources.size() > 1) {
      auto select_source = [this, load_board](const std::string& src) {
        if (active_online_source_ == src) return;
        active_online_source_ = src;
        user_store_.online_source = src;
        user_store_.save();
        if (!search_query_.empty()) {
          load_discover();
          return;
        }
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
          board_offset_ = 0;
          board_has_more_ = false;
          board_loading_more_ = false;
          discover_tracks_.clear();
          list_.set_error("");
          list_.set_empty_state(tr(L"输入歌名或歌手搜索", L"Search by song or artist"), L"");
          set_list_items(discover_tracks_);
          sync_list_footer();
          invalidate();
          return;
        }
        if (next_bid == active_board_id_) {
          invalidate();
          return;
        }
        load_board(next_bid, false);
      };
      chips.push_back({tr(L"全部", L"All"), active_online_source_.empty(), [select_source](float) { select_source(""); }});
      for (const auto& src : summary_.online_sources) {
        chips.push_back({utf8_to_wide(summary_.source_short_name(src)), active_online_source_ == src,
                         [select_source, src](float) { select_source(src); }});
      }
    }
    if (!search_query_.empty()) {
      chips.push_back({tr(L"搜索结果 · ", L"Results · ") + std::to_wstring(list_.items().size()), true, [](float) {}});
    }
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
      auto cit = local_dir_counts_.find(dir);
      if (cit != local_dir_counts_.end() && cit->second > 0) label += L" (" + std::to_wstring(cit->second) + L")";
      chips.push_back({std::move(label), dir == local_dir_filter_, [this, dir](float) { load_library(search_query_, dir); }});
    }
  } else if (active_tab_ == MainTab::Podcast) {
    {
      bool is_remote = summary_.feed_is_remote("podcast", user_store_.podcast_source);
      std::string pod_region_id = summary_.feed_region_id("podcast");
      if (enabled_podcast_sources_.size() > 1) {
        auto add_pod = [&](const std::string& src) {
          chips.push_back({utf8_to_wide(summary_.podcast_source_label(src)), user_store_.podcast_source == src, [this, src](float) {
            if (user_store_.podcast_source != src) {
              user_store_.podcast_source = src;
              user_store_.save();
              load_podcasts();
            }
          }});
        };
        auto is_reg = [&](const std::string& s) { const auto* m = summary_.find_source_meta(s, "podcast"); return m && m->region; };
        for (const auto& src : enabled_podcast_sources_) if (!is_reg(src)) add_pod(src);
        for (const auto& src : enabled_podcast_sources_) if (is_reg(src)) add_pod(src);
      }
      if (!pod_region_id.empty() && user_store_.podcast_source == pod_region_id) {
        chips.push_back({utf8_to_wide(podcast_country_label(user_store_.podcast_country) + " ▾"), false, [this, menu_pt](float x) { open_podcast_country_menu(menu_pt(x)); }});
      }
      if (!search_query_.empty()) {
        chips.push_back({tr(L"搜索结果 · ", L"Results · ") + std::to_wstring(feeds_.size()), true, [](float) {}});
      }
      if (is_remote && !podcast_boards_.empty()) {
        chips.push_back({utf8_to_wide(podcast_board_label(active_podcast_genre_, podcast_boards_) + " ▾"), false, [this, menu_pt](float x) { open_podcast_board_menu(menu_pt(x)); }});
      }
    }
  } else if (active_tab_ == MainTab::Radio) {
    std::string radio_region_id = summary_.feed_region_id("radio");
    if (enabled_radio_sources_.size() > 1) {
      auto add_radio = [&](const std::string& src) {
        chips.push_back({utf8_to_wide(summary_.radio_source_label(src)), user_store_.radio_source == src, [this, src, radio_region_id](float) {
          if (user_store_.radio_source != src) {
            user_store_.radio_source = src;
            user_store_.save();
            radio_boards_.clear();
            active_radio_cat_.clear();
            active_radio_board_.clear();
            load_radios();
          }
        }});
      };
      auto is_reg = [&](const std::string& s) { const auto* m = summary_.find_source_meta(s, "radio"); return m && m->region; };
      for (const auto& src : enabled_radio_sources_) if (!is_reg(src)) add_radio(src);
      for (const auto& src : enabled_radio_sources_) if (is_reg(src)) add_radio(src);
    }
    if (!radio_region_id.empty() && user_store_.radio_source == radio_region_id) {
      chips.push_back({utf8_to_wide(radio_country_label(user_store_.radio_country, radio_countries_) + " ▾"), false, [this, menu_pt](float x) { open_radio_country_menu(menu_pt(x)); }});
    }
    if (!search_query_.empty()) {
      chips.push_back({tr(L"搜索结果 · ", L"Results · ") + std::to_wstring(list_.items().size()), true, [](float) {}});
    }
    if (summary_.feed_is_remote("radio", user_store_.radio_source)) {
      for (size_t i = 0; i < radio_boards_.size() && i < 12; ++i) {
        std::string bid = radio_boards_[i].id;
        chips.push_back({utf8_to_wide(radio_boards_[i].name), search_query_.empty() && bid == active_radio_board_, [this, bid](float) { active_radio_board_ = bid; load_radios(); }});
      }
    } else {
      chips.push_back({tr(L"全部", L"All"), search_query_.empty() && active_radio_cat_.empty(), [this](float) {
        search_query_.clear();
        tab_queries_[static_cast<size_t>(MainTab::Radio)].clear();
        set_search_edit_text("");
        active_radio_cat_.clear();
        apply_radio_filter();
      }});
      for (const auto& c : radio_categories_) {
        chips.push_back({utf8_to_wide(c), search_query_.empty() && active_radio_cat_ == c, [this, c](float) {
          search_query_.clear();
          tab_queries_[static_cast<size_t>(MainTab::Radio)].clear();
          set_search_edit_text("");
          active_radio_cat_ = c;
          apply_radio_filter();
        }});
      }
    }
  } else if (active_tab_ == MainTab::Mine) {
    chips.push_back({tr(L"最近播放", L"Recent"), mine_sub_ == MineSubTab::History, [this](float) { show_mine_sub(MineSubTab::History); }});
    std::string fav_lbl = user_store_.favorites.empty() ? tr_u8("音乐收藏", "Music") : (std::string(tr_u8("音乐收藏 (", "Music (")) + std::to_string(user_store_.favorites.size()) + ")");
    chips.push_back({utf8_to_wide(fav_lbl), mine_sub_ == MineSubTab::Favorites, [this](float) { show_mine_sub(MineSubTab::Favorites); }});
    size_t pod_n = user_store_.podcast_subs.size() + user_store_.podcast_fav_episodes.size();
    if (!enabled_podcast_sources_.empty() && pod_n > 0) {
      chips.push_back({utf8_to_wide(std::string(tr_u8("播客收藏 (", "Podcast (")) + std::to_string(pod_n) + ")"), mine_sub_ == MineSubTab::Podcast, [this](float) { show_mine_sub(MineSubTab::Podcast); }});
    }
    if (!enabled_radio_sources_.empty() && !user_store_.radio_subs.empty()) {
      chips.push_back({utf8_to_wide(std::string(tr_u8("电台收藏 (", "Radio (")) + std::to_string(user_store_.radio_subs.size()) + ")"), mine_sub_ == MineSubTab::Radio, [this](float) { show_mine_sub(MineSubTab::Radio); }});
    }
    std::string local_lbl = user_store_.playlists.empty() ? tr_u8("自建歌单", "Playlists") : (std::string(tr_u8("自建歌单 (", "Playlists (")) + std::to_string(user_store_.playlists.size()) + ")");
    chips.push_back({utf8_to_wide(local_lbl), mine_sub_ == MineSubTab::LocalPlaylists, [this](float) { show_mine_sub(MineSubTab::LocalPlaylists); }});
    for (const auto& src : logged_in_cloud_playlist_sources()) {
      std::string lbl;
      for (const auto& m : summary_.source_meta) if (m.id == src && !m.playlist_name.empty()) { lbl = m.playlist_name; break; }
      if (lbl.empty()) lbl = provider_short_name(src);
      auto cit = cloud_playlists_.find(src);
      if (cit != cloud_playlists_.end() && !cit->second.empty()) lbl += " (" + std::to_string(cit->second.size()) + ")";
      chips.push_back({utf8_to_wide(lbl), mine_sub_ == MineSubTab::CloudPlaylists && active_cloud_source_ == src, [this, src](float) {
        active_cloud_source_ = src;
        show_mine_sub(MineSubTab::CloudPlaylists);
      }});
    }
  }
  return chips;
}

void MainWindow::on_paint() {
  uint64_t prev_gen = d2d_.device_generation();
  if (!d2d_.begin_draw()) return;
  if (d2d_.device_generation() != prev_gen) {
    reset_gradient_brushes();
    list_.reset_device_resources();
    dock_.reset_device_resources();
  }
  img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
  ID2D1DeviceContext* dc = d2d_.dc();
  IDWriteFactory1* dw = d2d_.dwrite();
  dc->Clear(theme_.bg);
  if (!ensure_paint_resources()) {
    d2d_.end_draw();
    return;
  }

  float w = d2d_.dip_width();
  auto* brush = brush_.Get();
  auto* title_fmt = title_fmt_.Get();
  auto* btn_fmt = btn_fmt_.Get();

  // 顶部标题栏
  const wchar_t* page_titles[] = {tr(L"发现音乐", L"Discover"), tr(L"本地曲库", L"Library"), tr(L"故事播客", L"Podcast"), tr(L"网络电台", L"Radio"), tr(L"我的音乐", L"Mine")};
  std::wstring hdr = page_titles[static_cast<int>(active_tab_)];
  if (overlay_ == OverlayMode::Lyrics) hdr = tr(L"播放中", L"Now Playing");
  else if (overlay_ == OverlayMode::Queue) {
    size_t qn = user_store_.queue.size();
    int qi = user_store_.queue_index;
    std::wstring cnt = (qn > 0 && qi >= 0 && qi < static_cast<int>(qn)) ? (std::to_wstring(qi + 1) + L"/" + std::to_wstring(qn)) : std::to_wstring(qn);
    hdr = tr(L"队列 (", L"Queue (") + cnt + L")";
  }

  brush->SetColor(theme_.text_primary);
  dc->DrawText(hdr.c_str(), static_cast<UINT32>(hdr.size()),
               title_fmt, D2D1::RectF(18.0f, 8.0f, 260.0f, 46.0f), brush);

  // 顶部右侧操作区：统一三横（☰）菜单圆钮
  bool is_narrow = (w < 720.0f);
  {
    D2D1_RECT_F m_rc{w - 54.0f, 9.0f, w - 18.0f, 45.0f};
    brush->SetColor(D2D1::ColorF(theme_.text_primary.r, theme_.text_primary.g, theme_.text_primary.b, theme_.is_dark ? 0.035f : 0.028f));
    dc->FillRoundedRectangle(D2D1::RoundedRect(m_rc, 18.0f, 18.0f), brush);
    brush->SetColor(theme_.text_secondary);
    dock_.icons().draw(dc, brush, m_rc, IconKind::Menu, 18.0f);
  }

  // 页内常驻搜索栏（覆盖层打开时隐藏）
  if (overlay_ == OverlayMode::None) {
    D2D1_RECT_F s_rc = inline_search_rect(w);
    brush->SetColor(theme_.card);
    dc->FillRoundedRectangle(D2D1::RoundedRect(s_rc, 12.0f, 12.0f), brush);
    brush->SetColor(search_focused_ ? theme_.accent : theme_.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(s_rc, 12.0f, 12.0f), brush, search_focused_ ? 1.5f : 1.0f);
    brush->SetColor(search_focused_ ? theme_.accent : theme_.text_secondary);
    D2D1_RECT_F ico_rc{s_rc.left + 10.0f, s_rc.top, s_rc.left + 30.0f, s_rc.bottom};
    dock_.icons().draw(dc, brush, ico_rc, IconKind::Search, 15.0f);
    if (!get_search_edit_text().empty()) {
      D2D1_RECT_F c_rc = inline_search_clear_rect(w);
      if (search_clear_hover_) {
        brush->SetColor(theme_.surface_hover);
        dc->FillRoundedRectangle(D2D1::RoundedRect(c_rc, 12.0f, 12.0f), brush);
      }
      brush->SetColor(search_clear_hover_ ? theme_.text_primary : theme_.text_secondary);
      dock_.icons().draw(dc, brush, c_rc, IconKind::Close, 13.0f, 1.85f);
    }
  }

  // 芯片栏（与 on_lbutton_down 共享 build_chips，支持小窗滚轮横滑）
  const std::vector<ChipItem>* paint_chips = overlay_ == OverlayMode::None ? &get_chips() : nullptr;
  float total_chip_w = 0.0f;
  if (paint_chips) {
    for (const auto& chip : *paint_chips) total_chip_w += chip_width(chip.label) + 8.0f;
  }
  chip_max_scroll_ = std::max(0.0f, (total_chip_w > 0.0f ? total_chip_w - 8.0f : 0.0f) - (w - 36.0f));
  chip_scroll_x_ = std::clamp(chip_scroll_x_, 0.0f, chip_max_scroll_);
  float cx = 18.0f - chip_scroll_x_;
  dc->PushAxisAlignedClip(D2D1::RectF(18.0f, kChipBarTop - 2.0f, w - 18.0f, kChipBarBot + 2.0f), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
  if (paint_chips) {
    for (const auto& chip : *paint_chips) {
      float cw = chip_width(chip.label);
      if (cx + cw >= 18.0f && cx <= w - 18.0f) {
        D2D1_RECT_F rc{cx, kChipBarTop, cx + cw, kChipBarBot};
        brush->SetColor(chip.selected ? theme_.accent_soft : theme_.surface);
        dc->FillRoundedRectangle(D2D1::RoundedRect(rc, 14.0f, 14.0f), brush);
        brush->SetColor(chip.selected ? theme_.accent : theme_.text_secondary);
        dc->DrawText(chip.label.c_str(), static_cast<UINT32>(chip.label.size()), btn_fmt, rc, brush);
      }
      cx += cw + 8.0f;
    }
  }
  if (paint_chips && chip_max_scroll_ > 2.0f) {
    float fade_cy = (kChipBarTop + kChipBarBot) * 0.5f;
    auto draw_fade = [&](float x0, float x1, bool left_opaque, Microsoft::WRL::ComPtr<ID2D1LinearGradientBrush>& gb) {
      if (!gb) {
        D2D1_COLOR_F solid = theme_.bg, clear = theme_.bg;
        clear.a = 0.0f;
        D2D1_GRADIENT_STOP stops[2] = {{0.0f, left_opaque ? solid : clear}, {1.0f, left_opaque ? clear : solid}};
        Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> col;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 2, &col)))
          dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({0.0f, fade_cy}, {1.0f, fade_cy}), col.Get(), &gb);
      }
      if (gb) {
        gb->SetStartPoint({x0, fade_cy});
        gb->SetEndPoint({x1, fade_cy});
        dc->FillRectangle(D2D1::RectF(x0, kChipBarTop - 2.0f, x1, kChipBarBot + 2.0f), gb.Get());
      }
    };
    if (chip_scroll_x_ > 2.0f) draw_fade(18.0f, 44.0f, true, chip_fade_l_);
    if (chip_scroll_x_ < chip_max_scroll_ - 2.0f) draw_fade(w - 44.0f, w - 18.0f, false, chip_fade_r_);
  }
  dc->PopAxisAlignedClip();


  // 主体内容：播放/歌词覆盖层（宽屏左大封面+右歌词；窄屏点击封面↔歌词切换）或虚拟化曲目列表
  slow_cancel_rc_ = {};
  dl_cancel_rc_ = {};
  if (overlay_ == OverlayMode::Lyrics) {
    D2D1_RECT_F rc = list_.bounds();
    rc.bottom = std::min(rc.bottom, dock_.bounds().top - 8.0f);
    float rc_w = rc.right - rc.left;
    const TrackItem* cur_tr = player_.current_track();
    auto draw_cover_block = [&](D2D1_RECT_F area) {
      float aw = area.right - area.left;
      float ah = area.bottom - area.top;
      float side = std::clamp(std::min(aw - 32.0f, ah - 76.0f), 120.0f, 280.0f);
      float cx = area.left + (aw - side) * 0.5f;
      float cy = area.top + std::max(12.0f, (ah - side - 56.0f) * 0.5f);
      D2D1_RECT_F cov_rc{cx, cy, cx + side, cy + side};
      float target_s = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
      if (!np_cover_anim_ && target_s != np_cover_scale_) { np_cover_anim_ = true; SetTimer(hwnd_, kTimerRescan, 16, nullptr); }
      float inset = side * (1.0f - np_cover_scale_) * 0.5f;
      D2D1_RECT_F draw_rc{cov_rc.left + inset, cov_rc.top + inset, cov_rc.right - inset, cov_rc.bottom - inset};
      ID2D1Bitmap* bmp = nullptr;
      if (cur_tr) {
        std::string pic_key = !player_.active_cover().empty()
                                  ? player_.active_cover()
                                  : (!cur_tr->pic.empty() ? cur_tr->pic : ((cur_tr->kind == "library" && cur_tr->has_cover) ? cur_tr->rid : std::string()));
        bmp = img_cache_.get_or_request(pic_key, cur_tr->kind == "library", true);
      }
      if (bmp) {
        dc->DrawBitmap(bmp, draw_rc);
      } else {
        draw_cover_placeholder(dc, brush, dock_.icons(), draw_rc, 18.0f * np_cover_scale_, cur_tr ? cur_tr->kind : "", theme_, true);
      }
      std::wstring t_title = cur_tr ? utf8_to_wide(cur_tr->title) : tr(L"未在播放", L"Not Playing");
      std::wstring t_sub = cur_tr ? (utf8_to_wide(cur_tr->artist) + (player_.is_proxied() ? tr(L" · 代理", L" · Proxy") : L"")) : tr(L"选择曲目、播客或电台开始聆听", L"Select a track, podcast, or radio station");
      brush->SetColor(theme_.text_primary);
      dc->DrawText(t_title.c_str(), static_cast<UINT32>(t_title.size()), btn_fmt,
                   D2D1::RectF(area.left + 16.0f, cov_rc.bottom + 12.0f, area.right - 16.0f, cov_rc.bottom + 36.0f), brush);
      brush->SetColor(theme_.text_secondary);
      dc->DrawText(t_sub.c_str(), static_cast<UINT32>(t_sub.size()), btn_fmt,
                   D2D1::RectF(area.left + 16.0f, cov_rc.bottom + 36.0f, area.right - 16.0f, cov_rc.bottom + 58.0f), brush);
    };
    auto draw_lyrics_block = [&](D2D1_RECT_F area) {
      const auto& lrc = player_.lyrics();
      if (lrc.empty()) {
        brush->SetColor(theme_.text_secondary);
        const wchar_t* no_lrc = tr(L"暂无同步歌词", L"No synced lyrics");
        dc->DrawText(no_lrc, static_cast<UINT32>(wcslen(no_lrc)), btn_fmt, area, brush);
      } else {
        int visible_rows = 4;
        int start = compute_lyric_start(area, lrc, nullptr, &visible_rows);
        int end = std::min(static_cast<int>(lrc.size()) - 1, start + visible_rows);
        float y = area.top + 20.0f;
        int cur_lrc = player_.active_lyric_idx();
        for (int i = start; i <= end && y + 34.0f <= area.bottom; ++i) {
          bool hl = (i == cur_lrc);
          D2D1_COLOR_F col = hl ? theme_.lyric_active : theme_.text_secondary;
          if (!hl) col.a *= (cur_lrc >= 0 && (i == cur_lrc - 1 || i == cur_lrc + 1)) ? 0.7f : 0.4f;
          brush->SetColor(col);
          std::wstring wt = utf8_to_wide(lrc[static_cast<size_t>(i)].text);
          dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), hl ? lrc_active_fmt_.Get() : lrc_fmt_.Get(),
                       D2D1::RectF(area.left + 20.0f, y, area.right - 20.0f, y + 34.0f), brush);
          y += 38.0f;
        }
      }
    };
    bool can_lrc = cur_tr && cur_tr->kind != "radio" && cur_tr->kind != "podcast";
    if (!is_narrow && rc_w >= 640.0f) {
      float left_w = std::clamp(rc_w * 0.44f, 260.0f, 340.0f);
      float split_x = rc.left + left_w;
      draw_cover_block(D2D1::RectF(rc.left, rc.top, split_x, rc.bottom));
      draw_lyrics_block(D2D1::RectF(split_x + 12.0f, rc.top, rc.right, rc.bottom));
    } else if (lyrics_in_cover_ && can_lrc) {
      draw_lyrics_block(rc);
    } else {
      draw_cover_block(rc);
    }
  } else {
    np_cover_scale_ = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
    np_cover_anim_ = false;
    std::string active_key;
    if (auto cur = player_.current_track()) active_key = cur->canonical_key();
    uint64_t now_ms = GetTickCount64();
    bool show_boot_bar = boot_connecting_ && (now_ms - boot_started_ms_ >= 2000);
    bool show_sweep = (scan_bar_delay_ms_ > 0 && now_ms >= scan_bar_delay_ms_) || (now_ms < scan_bar_hide_ms_);
    if (scan_bar_delay_ms_ > 0 && now_ms >= scan_bar_delay_ms_ && !scan_bar_since_ms_) scan_bar_since_ms_ = now_ms;
    bool is_queue = (overlay_ == OverlayMode::Queue);
    bool show_badge = is_queue || active_tab_ == MainTab::Mine ||
                      (active_tab_ == MainTab::Discover && !search_query_.empty() &&
                       active_online_source_.empty() && summary_.online_sources.size() > 1);
    list_.render(dc, dw, img_cache_, theme_, active_key, &vips_, is_queue, show_badge);
    if (show_boot_bar || (show_sweep && tab_bar_active(now_ms))) {
      float bar_w = (std::max)(80.0f, w * 0.38f), eased = 0.5f - 0.5f * std::cos((static_cast<float>(now_ms % 1150) / 1150.0f) * 3.14159265f);
      float x0 = -bar_w + (w + bar_w) * eased;
      if (!sweep_brush_) {
        D2D1_GRADIENT_STOP stops[3] = {{0.0f, D2D1::ColorF(theme_.accent.r, theme_.accent.g, theme_.accent.b, 0.0f)}, {0.5f, theme_.accent}, {1.0f, D2D1::ColorF(theme_.accent.r, theme_.accent.g, theme_.accent.b, 0.0f)}};
        Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> sc;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 3, sc.GetAddressOf())))
          dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({0.0f, 52.0f}, {1.0f, 52.0f}), sc.Get(), sweep_brush_.GetAddressOf());
      }
      if (sweep_brush_) {
        sweep_brush_->SetStartPoint({x0, 52.0f}); sweep_brush_->SetEndPoint({x0 + bar_w, 52.0f});
        dc->FillRectangle(D2D1::RectF(x0, 52.0f, x0 + bar_w, 54.0f), sweep_brush_.Get());
      }
    }
    bool show_dl = toast_msg_.empty() && batch_dl_running_;
    bool show_slow = !show_dl && toast_msg_.empty() && tab_loading_since_ms_ > 0 && active_tab_ == tab_loading_tab_ && now_ms - tab_loading_since_ms_ >= 5000;
    if (show_dl || show_slow) {
      std::wstring wt = show_dl ? utf8_to_wide(batch_dl_status_.empty() ? tr_u8("下载中…", "Downloading…") : batch_dl_status_) : tr(L"网络较慢", L"Slow network");
      float pill_w = show_dl ? 176.0f : 158.0f;
      float x = w * 0.5f - pill_w * 0.5f;
      D2D1_RECT_F bar{x, 10.0f, x + pill_w, 44.0f}, brc{x + pill_w - 60.0f, 14.0f, x + pill_w - 8.0f, 40.0f};
      brush->SetColor(theme_.surface); dc->FillRoundedRectangle(D2D1::RoundedRect(bar, 17.0f, 17.0f), brush);
      if (show_dl) {
        float pct = std::clamp(batch_dl_progress_, 0.06f, 1.0f);
        brush->SetColor(theme_.accent);
        dc->FillRoundedRectangle(D2D1::RoundedRect({x + 14.0f, 41.5f, x + 14.0f + (pill_w - 28.0f) * pct, 44.0f}, 1.25f, 1.25f), brush);
      }
      brush->SetColor(theme_.border); dc->DrawRoundedRectangle(D2D1::RoundedRect(bar, 17.0f, 17.0f), brush, 1.0f);
      brush->SetColor(show_dl ? theme_.text_primary : theme_.text_secondary); dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), btn_fmt, {x + 12.0f, 10.0f, brc.left - 6.0f, 44.0f}, brush);
      (show_dl ? dl_cancel_rc_ : slow_cancel_rc_) = brc;
      brush->SetColor(theme_.surface_hover); dc->FillRoundedRectangle(D2D1::RoundedRect(brc, 13.0f, 13.0f), brush);
      brush->SetColor(show_dl ? theme_.danger : theme_.text_primary); const wchar_t* cancel_lbl = tr(L"取消", L"Cancel"); dc->DrawText(cancel_lbl, static_cast<UINT32>(wcslen(cancel_lbl)), btn_fmt, brc, brush);
    }
  }

  // 底部合一 Dock
  dock_.render(dc, dw, img_cache_, theme_, active_tab_, player_, user_store_);

  // 搜索历史下拉浮层（聚焦且空输入时展示最近 8 条，浮于芯片与列表上方）
  if (overlay_ == OverlayMode::None && search_history_open_) {
    const auto& hist = current_search_history();
    size_t count = std::min<size_t>(hist.size(), 8);
    if (count > 0) {
      D2D1_RECT_F pr = search_history_popup_rect();
      D2D1_RECT_F sh{pr.left, pr.top + 4.0f, pr.right, pr.bottom + 4.0f};
      brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, theme_.is_dark ? 0.34f : 0.12f));
      dc->FillRoundedRectangle(D2D1::RoundedRect(sh, 13.0f, 13.0f), brush);
      brush->SetColor(theme_.card);
      dc->FillRoundedRectangle(D2D1::RoundedRect(pr, 13.0f, 13.0f), brush);
      brush->SetColor(theme_.border);
      dc->DrawRoundedRectangle(D2D1::RoundedRect(pr, 13.0f, 13.0f), brush, 1.0f);

      float ry = pr.top + 6.0f;
      for (size_t i = 0; i < count; ++i) {
        D2D1_RECT_F row_rc{pr.left + 6.0f, ry, pr.right - 6.0f, ry + 34.0f};
        bool row_hov = (static_cast<int>(i) == search_hist_hover_idx_);
        if (row_hov) {
          brush->SetColor(theme_.surface_hover);
          dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, 8.0f, 8.0f), brush);
        }
        D2D1_RECT_F ico_rc{row_rc.left + 8.0f, row_rc.top, row_rc.left + 26.0f, row_rc.bottom};
        brush->SetColor(theme_.text_secondary);
        dock_.icons().draw(dc, brush, ico_rc, IconKind::Search, 13.0f);

        std::wstring kw = utf8_to_wide(hist[i]);
        brush->SetColor(theme_.text_primary);
        dc->DrawText(kw.c_str(), static_cast<UINT32>(kw.size()), search_hist_fmt_.Get(),
                     D2D1::RectF(ico_rc.right + 6.0f, row_rc.top, row_rc.right - 34.0f, row_rc.bottom), brush);

        D2D1_RECT_F del_rc{row_rc.right - 30.0f, row_rc.top + 4.0f, row_rc.right - 4.0f, row_rc.bottom - 4.0f};
        if (row_hov && search_hist_hover_del_) {
          brush->SetColor(theme_.border);
          dc->FillRoundedRectangle(D2D1::RoundedRect(del_rc, 8.0f, 8.0f), brush);
        }
        brush->SetColor((row_hov && search_hist_hover_del_) ? theme_.danger : theme_.text_secondary);
        dock_.icons().draw(dc, brush, del_rc, IconKind::Close, 11.5f, 1.75f);
        ry += 34.0f;
      }

      brush->SetColor(theme_.border);
      dc->DrawLine(D2D1::Point2F(pr.left + 12.0f, ry + 4.0f),
                   D2D1::Point2F(pr.right - 12.0f, ry + 4.0f), brush, 1.0f);
      ry += 9.0f;

      D2D1_RECT_F clr_rc{pr.left + 6.0f, ry, pr.right - 6.0f, ry + 34.0f};
      if (search_hist_hover_clear_) {
        brush->SetColor(theme_.surface_hover);
        dc->FillRoundedRectangle(D2D1::RoundedRect(clr_rc, 8.0f, 8.0f), brush);
      }
      brush->SetColor(search_hist_hover_clear_ ? theme_.text_primary : theme_.text_secondary);
      const wchar_t* clr_lbl = tr(L"清空历史", L"Clear history");
      dc->DrawText(clr_lbl, static_cast<UINT32>(wcslen(clr_lbl)), btn_fmt, clr_rc, brush);
    }
  }

  // Toast 提示条（顶栏正中，与顶栏 36px 按钮齐平，按文案自适应宽度）
  toast_rc_ = {};
  if (!toast_msg_.empty()) {
    std::wstring wt = utf8_to_wide((toast_until_ms_ == 0 && !exporting_) ? (toast_msg_ + "  ×") : toast_msg_);
    float tw = std::clamp(static_cast<float>(wt.size()) * 14.0f + 44.0f, 120.0f, std::min(520.0f, w - 40.0f));
    D2D1_RECT_F trc{w * 0.5f - tw * 0.5f, 9.0f, w * 0.5f + tw * 0.5f, 45.0f};
    toast_rc_ = trc;
    brush->SetColor(toast_err_ ? theme_.danger : theme_.text_primary);
    dc->FillRoundedRectangle(D2D1::RoundedRect(trc, 18.0f, 18.0f), brush);
    brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f));
    dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), btn_fmt, trc, brush);
  }

  bool recreated = false;
  d2d_.end_draw(&recreated);
  if (recreated) {
    // 设备丢失并重建后，立即丢弃旧 GPU 位图与缓存画刷（保留 CPU 解码缓存）并重绘一帧
    reset_gradient_brushes();
    list_.reset_device_resources();
    dock_.reset_device_resources();
    img_cache_.sync_device(d2d_.dc(), d2d_.device_generation());
    invalidate(false);
  }
}

void MainWindow::on_mouse_move(float dip_x, float dip_y) {
  last_mouse_y_ = dip_y;
  if (dock_drag_ != DockDragMode::None) {
    if (dock_drag_ == DockDragMode::Seek) {
      if (player_.duration() > 0.1) {
        player_.seek(dock_.seek_ratio_for_x(dip_x) * player_.duration());
      }
    } else if (dock_drag_ == DockDragMode::Volume) {
      player_.set_volume(dock_.volume_ratio_for_x(dip_x));
    }
    invalidate(false);
    return;
  }

  TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd_, 0};
  TrackMouseEvent(&tme);

  bool ui_changed = false;
  bool new_clear_hov = false;
  if (overlay_ == OverlayMode::None && !get_search_edit_text().empty()) {
    D2D1_RECT_F c_rc = inline_search_clear_rect(d2d_.dip_width());
    new_clear_hov = (dip_x >= c_rc.left && dip_x <= c_rc.right && dip_y >= c_rc.top && dip_y <= c_rc.bottom);
  }
  if (new_clear_hov != search_clear_hover_) {
    search_clear_hover_ = new_clear_hov;
    ui_changed = true;
  }

  int new_hist_idx = -1;
  bool new_hist_del = false;
  bool new_hist_clr = false;
  bool over_popup = false;
  if (overlay_ == OverlayMode::None && search_history_open_) {
    const auto& hist = current_search_history();
    size_t count = std::min<size_t>(hist.size(), 8);
    if (count > 0) {
      D2D1_RECT_F pr = search_history_popup_rect();
      if (dip_x >= pr.left && dip_x <= pr.right && dip_y >= pr.top && dip_y <= pr.bottom) {
        over_popup = true;
        float ry = pr.top + 6.0f;
        float rows_end = ry + static_cast<float>(count) * 34.0f;
        if (dip_y >= ry && dip_y < rows_end) {
          new_hist_idx = static_cast<int>((dip_y - ry) / 34.0f);
          new_hist_del = (dip_x >= pr.right - 36.0f && dip_x <= pr.right - 10.0f);
        } else if (dip_y >= rows_end + 9.0f && dip_y <= rows_end + 43.0f) {
          new_hist_clr = true;
        }
      }
    }
  }
  if (new_hist_idx != search_hist_hover_idx_ || new_hist_del != search_hist_hover_del_ || new_hist_clr != search_hist_hover_clear_) {
    search_hist_hover_idx_ = new_hist_idx;
    search_hist_hover_del_ = new_hist_del;
    search_hist_hover_clear_ = new_hist_clr;
    ui_changed = true;
  }

  if (over_popup) {
    if (list_.on_mouse_leave()) ui_changed = true;
  } else if (overlay_ != OverlayMode::Lyrics && list_.on_mouse_move(dip_x, dip_y)) {
    ui_changed = true;
  }
  if (ui_changed) invalidate(false);
}

int MainWindow::compute_lyric_start(const D2D1_RECT_F& area, const std::vector<LyricLine>& lrc,
                                    int* max_start_out, int* visible_rows_out) {
  auto cur_tr = player_.current_track();
  std::string cur_key = cur_tr ? cur_tr->canonical_key() : "";
  if (cur_key != last_lyric_track_key_) {
    last_lyric_track_key_ = cur_key;
    lyric_scroll_offset_ = 0;
    lyric_manual_until_ms_ = 0;
  }
  int visible_rows = std::max(4, static_cast<int>((area.bottom - area.top - 32.0f) / 38.0f));
  int max_start = std::max(0, static_cast<int>(lrc.size()) - visible_rows);
  if (max_start_out) *max_start_out = max_start;
  if (visible_rows_out) *visible_rows_out = visible_rows;
  int cur = std::max(0, player_.active_lyric_idx());
  int auto_start = std::clamp(cur - visible_rows / 2, 0, max_start);
  int start = (GetTickCount64() < lyric_manual_until_ms_)
                  ? std::clamp(lyric_scroll_offset_, 0, max_start)
                  : auto_start;
  lyric_scroll_offset_ = start;
  return start;
}

void MainWindow::on_mouse_wheel(short delta) {
  if (overlay_ == OverlayMode::Lyrics) {
    D2D1_RECT_F rc = list_.bounds();
    rc.bottom = std::min(rc.bottom, dock_.bounds().top - 8.0f);
    bool narrow = (d2d_.dip_width() < 720.0f) || ((rc.right - rc.left) < 640.0f);
    if (narrow && !lyrics_in_cover_) return;
    const auto& lrc = player_.lyrics();
    if (!lrc.empty()) {
      int max_start = 0;
      int start = compute_lyric_start(rc, lrc, &max_start);
      int step = (delta > 0) ? -2 : 2;
      lyric_scroll_offset_ = std::clamp(start + step, 0, max_start);
      lyric_manual_until_ms_ = GetTickCount64() + 4000;
      invalidate(false);
    }
    return;
  }
  if (overlay_ == OverlayMode::None && search_history_open_ && !current_search_history().empty()) {
    D2D1_RECT_F pr = search_history_popup_rect();
    if (last_mouse_y_ >= pr.top && last_mouse_y_ <= pr.bottom) return;
  }
  if (overlay_ == OverlayMode::None && last_mouse_y_ >= kChipBarTop - 4.0f && last_mouse_y_ <= kChipBarBot + 4.0f && chip_max_scroll_ > 0.0f) {
    chip_scroll_x_ = std::clamp(chip_scroll_x_ - static_cast<float>(delta) * 0.5f, 0.0f, chip_max_scroll_);
    invalidate(false);
    return;
  }
  list_.on_wheel(static_cast<float>(delta));
  SetTimer(hwnd_, kTimerInertia, 16, nullptr);
}

void MainWindow::on_lbutton_down(float dip_x, float dip_y) {
  float w = d2d_.dip_width();
  if (dl_cancel_rc_.right > dl_cancel_rc_.left && dip_x >= dl_cancel_rc_.left && dip_x <= dl_cancel_rc_.right && dip_y >= dl_cancel_rc_.top && dip_y <= dl_cancel_rc_.bottom) {
    if (batch_dl_running_) {
      ++batch_dl_seq_;
      batch_dl_running_ = false;
      batch_dl_progress_ = 0.0f;
      batch_dl_status_.clear();
      batch_dl_cancel_->store(true);
      show_toast(tr_u8("已取消下载", "Download cancelled"), false);
      invalidate(false);
      json::Value out; std::string err; MuzikoBridge::instance().invoke("cancel_downloads", {}, out, err);
    }
    return;
  }
  if (slow_cancel_rc_.right > slow_cancel_rc_.left && dip_x >= slow_cancel_rc_.left && dip_x <= slow_cancel_rc_.right && dip_y >= slow_cancel_rc_.top && dip_y <= slow_cancel_rc_.bottom) {
    ++req_gen_; set_tab_loading(active_tab_, false);
    board_loading_more_ = false; local_loading_more_ = false; sync_list_footer();
    if (list_.items().empty()) list_.set_empty_state(tr(L"已取消加载", L"Loading cancelled"), L"");
    invalidate(); return;
  }

  // 顶部按钮点击：右上角 ☰ 菜单
  if (dip_y >= 9.0f && dip_y <= 45.0f) {
    if (dip_x >= w - 54.0f && dip_x <= w - 18.0f) {
      search_history_open_ = false;
      if (GetFocus() == search_edit_) SetFocus(hwnd_);
      POINT pt{static_cast<LONG>((w - 18.0f) * d2d_.dpi() / 96.0f),
               static_cast<LONG>(48.0f * d2d_.dpi() / 96.0f)};
      ClientToScreen(hwnd_, &pt);
      open_header_menu(pt);
      return;
    }
  }

  // 搜索历史下拉浮层点击（优先于芯片与列表拦截）
  if (overlay_ == OverlayMode::None && search_history_open_) {
    const auto& hist = current_search_history();
    size_t count = std::min<size_t>(hist.size(), 8);
    if (count > 0) {
      D2D1_RECT_F pr = search_history_popup_rect();
      if (dip_x >= pr.left && dip_x <= pr.right && dip_y >= pr.top && dip_y <= pr.bottom) {
        float ry = pr.top + 6.0f;
        float rows_end = ry + static_cast<float>(count) * 34.0f;
        if (dip_y >= ry && dip_y < rows_end) {
          size_t idx = static_cast<size_t>((dip_y - ry) / 34.0f);
          if (idx < count) {
            std::string kw = hist[idx];
            if (dip_x >= pr.right - 36.0f && dip_x <= pr.right - 10.0f) {
              if (active_tab_ == MainTab::Podcast) user_store_.remove_podcast_history_item(kw);
              else if (active_tab_ == MainTab::Radio) user_store_.remove_radio_history_item(kw);
              else user_store_.remove_search_history_item(kw);
              if (current_search_history().empty()) search_history_open_ = false;
              invalidate(false);
              return;
            }
            search_history_open_ = false;
            set_search_edit_text(kw);
            SetFocus(hwnd_);
            submit_inline_search(kw);
            return;
          }
        } else if (dip_y >= rows_end + 9.0f && dip_y <= rows_end + 43.0f) {
          if (active_tab_ == MainTab::Podcast) user_store_.clear_podcast_history();
          else if (active_tab_ == MainTab::Radio) user_store_.clear_radio_history();
          else user_store_.clear_search_history();
          search_history_open_ = false;
          invalidate(false);
          return;
        }
        return;
      }
    }
  }

  // 页内搜索栏点击（清除按钮或聚焦输入）
  if (overlay_ == OverlayMode::None) {
    D2D1_RECT_F s_rc = inline_search_rect(w);
    if (dip_x >= s_rc.left && dip_x <= s_rc.right && dip_y >= s_rc.top && dip_y <= s_rc.bottom) {
      if (!get_search_edit_text().empty()) {
        D2D1_RECT_F c_rc = inline_search_clear_rect(w);
        if (dip_x >= c_rc.left && dip_x <= c_rc.right && dip_y >= c_rc.top && dip_y <= c_rc.bottom) {
          clear_inline_search();
          return;
        }
      }
      focus_search_bar();
      return;
    }
  }

  if (search_history_open_ || GetFocus() == search_edit_) {
    search_history_open_ = false;
    if (GetFocus() == search_edit_) SetFocus(hwnd_);
    invalidate(false);
  }

  // 芯片栏点击（与 on_paint 共享缓存的 get_chips）
  if (overlay_ == OverlayMode::None && dip_y >= kChipBarTop && dip_y <= kChipBarBot && dip_x >= 18.0f && dip_x <= w - 18.0f) {
    const auto& chips = get_chips();
    int idx = hit_test_chip(chips, chip_scroll_x_, dip_x);
    if (idx >= 0) {
      float prev_scroll = chip_scroll_x_;
      ensure_chip_visible(idx);
      auto fn = chips[static_cast<size_t>(idx)].on_click;
      if (fn) fn(dip_x);
      if (chip_scroll_x_ != prev_scroll) invalidate(false);
      return;
    }
  }


  // Dock 栏点击
  auto dhit = dock_.hit_test(dip_x, dip_y);
  switch (dhit.action) {
    case DockHitAction::TabDiscover: switch_tab(MainTab::Discover); return;
    case DockHitAction::TabLibrary: switch_tab(MainTab::Library); return;
    case DockHitAction::TabPodcast: switch_tab(MainTab::Podcast); return;
    case DockHitAction::TabRadio: switch_tab(MainTab::Radio); return;
    case DockHitAction::TabMine: switch_tab(MainTab::Mine); return;
    case DockHitAction::ToggleFav:
      if (const auto* cur = player_.current_track()) toggle_track_favorite(*cur);
      return;
    case DockHitAction::Prev: player_.play_previous(); return;
    case DockHitAction::PlayPause:
      trigger_play_or_fallback();
      return;
    case DockHitAction::Next: player_.play_next(false); return;
    case DockHitAction::Seek:
      if (player_.duration() > 0.1) {
        dock_drag_ = DockDragMode::Seek;
        SetCapture(hwnd_);
        player_.seek(dhit.seek_ratio * player_.duration());
      }
      return;
    case DockHitAction::OpenNowPlaying: {
      if (overlay_ == OverlayMode::Lyrics) {
        overlay_ = OverlayMode::None;
      } else {
        const TrackItem* tr = player_.current_track();
        bool has_cover = !player_.active_cover().empty() ||
                         (tr && (!tr->pic.empty() || (tr->kind == "library" && tr->has_cover)));
        bool can_lrc = tr && tr->kind != "radio" && tr->kind != "podcast";
        lyrics_in_cover_ = !has_cover && can_lrc;
        overlay_ = OverlayMode::Lyrics;
      }
      invalidate();
      return;
    }
    case DockHitAction::ToggleLyrics: {
      const TrackItem* tr = player_.current_track();
      if (!tr || tr->kind == "radio" || tr->kind == "podcast") return;
      if (overlay_ == OverlayMode::Lyrics) {
        overlay_ = OverlayMode::None;
      } else {
        lyrics_in_cover_ = true;
        overlay_ = OverlayMode::Lyrics;
      }
      invalidate();
      return;
    }
    case DockHitAction::ToggleQueue:
      if (overlay_ == OverlayMode::Queue) {
        overlay_ = OverlayMode::None;
        restore_or_reload_current_tab();
      } else {
        overlay_ = OverlayMode::Queue;
        list_.set_empty_state(tr(L"暂无曲目", L"No tracks"), L"");
        set_list_items(user_store_.queue);
        invalidate();
      }
      return;
    case DockHitAction::CycleMode: player_.cycle_play_mode(); return;
    case DockHitAction::CycleSpeed: player_.cycle_speed(); return;
    case DockHitAction::CycleSleep: player_.cycle_sleep_timer(); return;
    case DockHitAction::ToggleMute: player_.toggle_mute(); return;
    case DockHitAction::SetVolume:
      dock_drag_ = DockDragMode::Volume;
      SetCapture(hwnd_);
      player_.set_volume(dhit.seek_ratio);
      return;
    default: break;
  }

  // 播放/歌词覆盖层点击：窄屏封面↔歌词切换，歌词行点击跳转进度
  if (overlay_ == OverlayMode::Lyrics) {
    D2D1_RECT_F rc = list_.bounds();
    rc.bottom = std::min(rc.bottom, dock_.bounds().top - 8.0f);
    float rc_w = rc.right - rc.left;
    bool narrow = (w < 720.0f) || (rc_w < 640.0f);
    if (dip_x >= rc.left && dip_x <= rc.right && dip_y >= rc.top && dip_y <= rc.bottom) {
      const TrackItem* tr = player_.current_track();
      bool can_lrc = tr && tr->kind != "radio" && tr->kind != "podcast";
      if (narrow && !lyrics_in_cover_) {
        if (!can_lrc) return;
        lyrics_in_cover_ = true;
        invalidate();
        return;
      }
      float left_w = std::clamp(rc_w * 0.44f, 260.0f, 340.0f);
      float lrc_left = narrow ? rc.left : (rc.left + left_w + 12.0f);
      const auto& lrc = player_.lyrics();
      if (!lrc.empty() && dip_x >= lrc_left && dip_y >= rc.top + 20.0f) {
        int start = compute_lyric_start(rc, lrc);
        int row = static_cast<int>((dip_y - (rc.top + 20.0f)) / 38.0f);
        int idx = start + row;
        if (idx >= 0 && idx < static_cast<int>(lrc.size())) {
          lyric_manual_until_ms_ = 0;
          player_.seek(lrc[static_cast<size_t>(idx)].time_sec);
          return;
        }
      }
      if (narrow && lyrics_in_cover_) {
        lyrics_in_cover_ = false;
        invalidate();
      }
    }
    return;
  }

  // 列表点击
  auto lhit = list_.hit_test(dip_x, dip_y);
  if (lhit.action == ListHitAction::EmptyAction) {
    if (list_.has_error()) {
      if (!summary_.remote_error.empty() || summary_.sources.empty()) {
        bootstrap_health();
      } else if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::CloudPlaylists && !active_cloud_source_.empty()) {
        cloud_playlists_.erase(active_cloud_source_);
        cloud_errors_.erase(active_cloud_source_);
        load_cloud_playlists(active_cloud_source_, true);
      } else {
        reload_current_tab();
      }
    } else if (active_tab_ == MainTab::Library && overlay_ == OverlayMode::None) {
      on_command(kCmdPickMusicDir);
    }
    return;
  }
  if (lhit.action == ListHitAction::FooterAction && overlay_ == OverlayMode::None) {
    if (active_tab_ == MainTab::Library) load_more_library();
    else if (active_tab_ == MainTab::Discover) load_more_board();
    return;
  }
  if (lhit.index >= 0 && lhit.index < static_cast<int>(list_.items().size())) {
    const TrackItem& t = list_.items()[static_cast<size_t>(lhit.index)];
    if (lhit.action == ListHitAction::PlayCover) {
      if (t.kind == "podcast_feed") {
        open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source}, false);
      } else if (t.kind == "playlist") {
        open_collection_item(t, false);
      } else {
        auto cur = player_.current_track();
        if (cur && cur->canonical_key() == t.canonical_key()) player_.toggle_play();
        else if (t.kind == "radio") { queue_sort_mode_.clear(); player_.play_list({t}, 0); }
        else if (player_.play_insert_next(t)) active_queue_title_.clear();
      }
    } else if (lhit.action == ListHitAction::RowAction) {
      if (overlay_ == OverlayMode::Queue) {
        if (active_playlist_key_.rfind("_local:", 0) == 0 && lhit.index < static_cast<int>(user_store_.queue.size())) {
          user_store_.remove_from_playlist(active_playlist_key_.substr(7), user_store_.queue[static_cast<size_t>(lhit.index)].canonical_key());
        }
        active_queue_title_.clear();
        player_.remove_from_queue(lhit.index);
        set_list_items(user_store_.queue, false);
        invalidate();
      } else {
        on_rbutton_up(dip_x, dip_y, true);
      }
    } else if (lhit.action == ListHitAction::PlayRow) {
      if (t.kind == "podcast_feed") {
        open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source}, true);
      } else if (t.kind == "playlist") {
        open_collection_item(t, true);
      } else {
        auto cur = player_.current_track();
        if (cur && cur->canonical_key() == t.canonical_key()) {
          if (player_.is_playing() || player_.is_buffering()) {
            overlay_ = OverlayMode::Lyrics;
            invalidate();
          } else {
            player_.play();
          }
        } else {
          play_list_row(lhit.index);
        }
      }
    }
  }
}

void MainWindow::copy_to_clipboard(const std::string& utf8) {
  if (utf8.empty()) return;
  std::wstring w = utf8_to_wide(utf8);
  if (!OpenClipboard(hwnd_)) return;
  EmptyClipboard();
  size_t bytes = (w.size() + 1) * sizeof(wchar_t);
  HGLOBAL hmem = GlobalAlloc(GMEM_MOVEABLE, bytes);
  if (hmem) {
    void* dst = GlobalLock(hmem);
    if (dst) {
      wcscpy_s(static_cast<wchar_t*>(dst), w.size() + 1, w.c_str());
      GlobalUnlock(hmem);
      SetClipboardData(CF_UNICODETEXT, hmem);
    } else {
      GlobalFree(hmem);
    }
  }
  CloseClipboard();
  show_toast(tr_u8("已复制", "Copied"), false);
}

void MainWindow::show_track_info(const TrackItem& t) {
  std::string out;
  auto add = [&](const char* lbl, const std::string& val) {
    if (val.empty()) return;
    if (!out.empty()) out += "\r\n";
    out += lbl; out += ": "; out += val;
  };
  add(tr_u8("曲目标题", "Title"), t.title);
  add(tr_u8("歌手频道", "Artist"), t.artist);
  add(tr_u8("所属专辑", "Album"), t.album);
  std::string kind_lbl = t.kind == "library" ? tr_u8("曲库", "Library") : (t.kind == "online" ? tr_u8("发现", "Discover") : (t.kind == "podcast" ? tr_u8("播客", "Podcast") : (t.kind == "radio" ? tr_u8("电台", "Radio") : t.kind)));
  std::string src_lbl = t.source.empty() ? kind_lbl : (kind_lbl + " · " + provider_short_name(t.source) + " (" + t.source + ")");
  add(tr_u8("来源类型", "Source"), src_lbl);
  add(tr_u8("曲目编号", "Item ID"), t.rid);
  add(tr_u8("曲库目录", "Folder"), t.dir);
  add(tr_u8("会员标识", "Access"), t.vip_tag);
  const TrackItem* cur = player_.current_track();
  bool is_cur = cur && cur->canonical_key() == t.canonical_key();
  std::string tech;
  auto push_tech = [&](const std::string& s) { if (s.empty()) return; if (!tech.empty()) tech += " · "; tech += s; };
  if (is_cur && t.kind == "online") push_tech(quality_label(user_store_.quality));
  if (!t.codec.empty()) {
    std::string up = t.codec;
    for (char& ch : up) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    push_tech(up);
  }
  if (t.bitrate > 0) push_tech(std::to_string(t.bitrate) + " kbps");
  if (is_cur && player_.is_proxied()) push_tech(tr_u8("代理", "Proxy"));
  add(tr_u8("音频参数", "Audio"), tech);
  add(tr_u8("曲目时长", "Length"), t.duration);
  add(tr_u8("发布时间", "Date"), t.pub_date);
  if (!t.country.empty()) add(tr_u8("国家地区", "Region"), TrackItem::region_badge_name(t.country, t.kind == "radio"));
  add(tr_u8("所属分类", "Genre"), t.category);
  add(tr_u8("曲目标签", "Tags"), t.tags);
  add(tr_u8("本地路径", "File"), t.local_file());
  add(tr_u8("曲目地址", "Track"), t.url);
  if (t.direct_url != t.url) add(tr_u8("直链地址", "Direct"), t.direct_url);
  if (t.raw_url != t.url && t.raw_url != t.direct_url) add(tr_u8("来源地址", "Link"), t.raw_url);
  add(tr_u8("封面链接", "Cover"), t.pic);
  auto present = [this, out, t](const std::string& origin_url) {
    std::string body = out;
    if (!origin_url.empty() && origin_url != t.url && origin_url != t.direct_url && origin_url != t.raw_url) {
      if (!body.empty()) body += "\r\n";
      body += std::string(tr_u8("原始地址: ", "Origin: ")) + origin_url;
    }
    std::string ignored;
    if (dialogs::prompt_text(hwnd_, tr(L"曲目详情", L"Track Info"), tr(L"可自由选择复制单行，或点击「复制全部」", L"Select a line to copy, or click \"Copy All\""), body, true, ignored, true, L"", L"", L"", tr(L"复制全部", L"Copy All"), tr(L"复制全部", L"Copy All"))) {
      copy_to_clipboard(body);
    }
  };
  if (is_cur && player_.is_proxied() && t.kind == "online" && !t.source.empty() && !t.rid.empty()) {
    if (track_info_loading_) return;
    track_info_loading_ = true;
    std::string src = t.source, rid = t.rid, qual = quality_to_raw(user_store_.quality);
    run_bg_task([this, present, src, rid, qual]() -> std::function<void()> {
      json::Object args{{"kind", "online"}, {"source", src}, {"rid", rid}, {"quality", qual}};
      json::Value res; std::string err;
      std::string origin;
      if (MuzikoBridge::instance().invoke("url", args, res, err)) origin = res.str("url");
      return [this, present, origin]() { track_info_loading_ = false; present(origin); };
    });
    return;
  }
  present("");
}

void MainWindow::on_rbutton_up(float dip_x, float dip_y, bool align_right) {
  if (overlay_ == OverlayMode::Lyrics) return;
  if (overlay_ == OverlayMode::None) {
    if (dip_y < list_.bounds().top) return;
    if (search_history_open_ && !current_search_history().empty()) {
      D2D1_RECT_F pr = search_history_popup_rect();
      if (dip_x >= pr.left && dip_x <= pr.right && dip_y >= pr.top && dip_y <= pr.bottom) return;
    }
  }
  auto lhit = list_.hit_test(dip_x, dip_y);
  if (lhit.index < 0 || lhit.index >= static_cast<int>(list_.items().size())) return;
  const TrackItem t = list_.items()[static_cast<size_t>(lhit.index)];
  POINT pt{};
  GetCursorPos(&pt);
  UINT pop_flags = TPM_RETURNCMD | TPM_RIGHTBUTTON | (align_right ? TPM_RIGHTALIGN : 0);
  HMENU menu = CreatePopupMenu();
  if (t.kind == "podcast_feed") {
    bool sub = user_store_.is_podcast_subscribed(t.url);
    AppendMenuW(menu, MF_STRING, 1, tr(L"立即播放", L"Play Now"));
    if (summary_.can_write_library()) AppendMenuW(menu, MF_STRING, 4, tr(L"下载频道", L"Download Show"));
    AppendMenuW(menu, MF_STRING, 2, sub ? tr(L"取消订阅", L"Unfollow") : tr(L"订阅频道", L"Follow"));
    if (!t.url.empty()) AppendMenuW(menu, MF_STRING, 3, tr(L"复制链接", L"Copy Link"));
    SetForegroundWindow(hwnd_);
    int cmd = TrackPopupMenu(menu, pop_flags, pt.x, pt.y, 0, hwnd_, nullptr);
    DestroyMenu(menu);
    PodcastFeed feed{t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source};
    if (cmd == 1) open_podcast_feed(feed, false);
    else if (cmd == 4) {
      run_bg_task([this, fid = feed.id, furl = feed.url]() -> std::function<void()> {
        MuzikoClient cli; PodcastFeed dummy; std::vector<TrackItem> eps; std::string err;
        cli.fetch_podcast_episodes(fid, furl, dummy, eps, err);
        return [this, eps = std::move(eps), err]() mutable {
          if (!err.empty() || eps.empty()) show_toast(err.empty() ? tr_u8("该播客暂无内容", "No episodes available") : err, !err.empty());
          else start_batch_download(std::move(eps));
        };
      });
    } else if (cmd == 2) {
      bool added = user_store_.toggle_podcast_sub(feed);
      show_toast(added ? (std::string(tr_u8("已订阅：", "Followed: ")) + feed.name) : (std::string(tr_u8("已取消订阅：", "Unfollowed: ")) + feed.name), false);
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast) load_mine();
      else invalidate();
    } else if (cmd == 3) copy_to_clipboard(t.url);
    return;
  }
  if (t.kind == "playlist") {
    bool is_libdir = (t.source == "_libdir");
    bool is_local = (t.source == "_local");
    std::optional<PlaylistInfo> local_pl;
    if (is_local) {
      for (const auto& p : user_store_.playlists) if (p.id == t.rid) { local_pl = p; break; }
    }
    AppendMenuW(menu, MF_STRING, 1, tr(L"立即播放", L"Play Now"));
    if (is_libdir && !summary_.is_remote() && !summary_.root_dir.empty()) AppendMenuW(menu, MF_STRING, 5, tr(L"打开目录", L"Open Folder"));
    bool has_dl = !is_libdir && summary_.can_write_library() &&
        (!is_local || (local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.is_downloadable(); })));
    if (has_dl) AppendMenuW(menu, MF_STRING, 2, tr(L"下载歌单", L"Download Playlist"));
    bool is_online_pl = !is_local && !is_libdir;
    if (is_online_pl) AppendMenuW(menu, MF_STRING, 15, tr(L"存为歌单", L"Save as Playlist"));
    auto exp_srcs = exportable_playlist_sources();
    if (is_online_pl) exp_srcs.erase(std::remove(exp_srcs.begin(), exp_srcs.end(), t.source), exp_srcs.end());
    bool can_push = !exporting_ && !exp_srcs.empty() &&
        ((local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; })) ||
         (is_libdir && !is_podcast_dir(t.rid)) || is_online_pl);
    if (can_push) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      for (size_t i = 0; i < exp_srcs.size(); ++i) {
        AppendMenuW(menu, MF_STRING, static_cast<UINT_PTR>(20 + i), utf8_to_wide(std::string(tr_u8("推至", "Push to ")) + provider_short_name(exp_srcs[i])).c_str());
      }
    }
    if (local_pl) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, 3, tr(L"重新命名", L"Rename"));
      AppendMenuW(menu, MF_STRING, 4, tr(L"删除歌单", L"Delete"));
    }
    SetForegroundWindow(hwnd_);
    int cmd = TrackPopupMenu(menu, pop_flags, pt.x, pt.y, 0, hwnd_, nullptr);
    DestroyMenu(menu);
    if (cmd == 1) {
      open_collection_item(t, false);
    } else if (cmd == 5 && is_libdir && !summary_.root_dir.empty()) {
      std::string p = (t.rid.empty() || t.rid == "." || t.rid == "*") ? summary_.root_dir : (summary_.root_dir + "\\" + t.rid);
      std::replace(p.begin(), p.end(), '/', '\\');
      ShellExecuteW(hwnd_, L"open", utf8_to_wide(p).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    } else if (cmd == 2) {
      std::string dl_dir = std::string(tr_u8("歌单/", "Playlists/")) + (local_pl ? local_pl->name : t.title);
      if (local_pl) start_batch_download(local_pl->items, dl_dir);
      else {
        std::string src = t.source, id = t.rid;
        run_bg_task([this, src, id, dl_dir]() -> std::function<void()> {
          MuzikoClient cli; TrackItem pl; std::vector<TrackItem> tracks; std::string err;
          bool ok = cli.fetch_online_playlist_detail(src, id, "", 500, 0, pl, tracks, err);
          return [this, ok, tracks = std::move(tracks), err, dl_dir]() mutable {
            if (!ok || tracks.empty()) show_toast(err.empty() ? tr_u8("该歌单暂无曲目", "No tracks in playlist") : err, !err.empty());
            else start_batch_download(tracks, dl_dir);
          };
        });
      }
    } else if (cmd == 3 && local_pl) {
      std::string next_name;
      if (dialogs::prompt_text(hwnd_, tr(L"重新命名歌单", L"Rename Playlist"), L"", local_pl->name, false, next_name, false, tr(L"歌单名称", L"Playlist name")) && !next_name.empty()) {
        if (!user_store_.rename_playlist(local_pl->id, next_name)) show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true);
        else load_mine();
      }
    } else if (cmd == 4 && local_pl) {
      if (dialogs::confirm_action(hwnd_, tr(L"删除歌单", L"Delete Playlist"), utf8_to_wide(std::string(tr_u8("确定删除歌单「", "Delete playlist \"")) + local_pl->name + tr_u8("」吗？", "\"?" )))) {
        user_store_.delete_playlist(local_pl->id);
        load_mine();
      }
    } else if (cmd == 15) {
      std::string src = t.source, id = t.rid, fb = t.title;
      show_toast(tr_u8("正在存为歌单…", "Saving playlist…"));
      run_bg_task([this, src, id, fb]() -> std::function<void()> {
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
    } else if (cmd >= 20 && cmd < 20 + static_cast<int>(exp_srcs.size()) && can_push) {
      const auto& src = exp_srcs[static_cast<size_t>(cmd - 20)];
      if (is_libdir) export_playlist_async(src, "", {}, t.rid);
      else if (local_pl) export_playlist_async(src, local_pl->name, local_pl->items, "");
      else export_playlist_async(src, t.title, {}, "", t.source, t.rid);
    }
    return;
  }
  bool is_radio = (t.kind == "radio");
  bool fav = is_radio ? user_store_.is_radio_subscribed(t.canonical_key(), t.url) : user_store_.is_favorite(t.canonical_key());
  const wchar_t* fav_label = is_radio ? tr(L"收藏电台", L"Favorite") : tr(L"加入收藏", L"Favorite");
  AppendMenuW(menu, MF_STRING, 1, tr(L"立即播放", L"Play Now"));
  if (overlay_ != OverlayMode::Queue && !is_radio) AppendMenuW(menu, MF_STRING, 2, tr(L"下一首播", L"Play Next"));
  AppendMenuW(menu, MF_STRING, 3, fav ? tr(L"取消收藏", L"Unfavorite") : fav_label);
  HMENU pl_sub = nullptr;
  if (!is_radio) {
    if (user_store_.playlists.empty()) {
      AppendMenuW(menu, MF_STRING, 4, tr(L"加入歌单", L"Add to Playlist"));
    } else {
      pl_sub = CreatePopupMenu();
      for (size_t i = 0; i < user_store_.playlists.size() && i < 32; ++i) {
        AppendMenuW(pl_sub, MF_STRING, static_cast<UINT_PTR>(100 + i), utf8_to_wide(user_store_.playlists[i].name).c_str());
      }
      AppendMenuW(pl_sub, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(pl_sub, MF_STRING, 4, tr(L"新建歌单", L"New Playlist"));
      AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(pl_sub), tr(L"加入歌单", L"Add to Playlist"));
    }
  }
  if (summary_.can_write_library() && t.is_downloadable()) AppendMenuW(menu, MF_STRING, 5, t.kind == "podcast" ? tr(L"下载单集", L"Download Episode") : tr(L"下载歌曲", L"Download Track"));
  if (t.kind == "library" && !summary_.is_remote() && !summary_.root_dir.empty() && !t.local_file().empty()) AppendMenuW(menu, MF_STRING, 6, tr(L"打开目录", L"Open Folder"));
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, 7, tr(L"曲目详情", L"Track Info"));
  if (overlay_ == OverlayMode::Queue) {
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 8, tr(L"移出队列", L"Remove from Queue"));
  } else if (summary_.can_write_library() && t.kind == "library" && !t.local_file().empty()) {
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 10, tr(L"从曲库删除", L"Delete from Library"));
  }
  SetForegroundWindow(hwnd_);
  int cmd = TrackPopupMenu(menu, pop_flags, pt.x, pt.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
  if (cmd == 1) {
    play_list_row(lhit.index);
  } else if (cmd == 2) {
    if (player_.enqueue_next(t)) active_queue_title_.clear(); invalidate();
  } else if (cmd == 3) {
    toggle_track_favorite(t);
  } else if (cmd == 4) {
    std::string name;
    if (dialogs::prompt_text(hwnd_, tr(L"新建歌单并加入", L"New Playlist"), L"", "", false, name, false, tr(L"歌单名称", L"Playlist name")) && !name.empty()) {
      std::string pl_id = user_store_.create_playlist(name);
      if (pl_id.empty()) { show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true); return; }
      user_store_.add_to_playlist(pl_id, t);
      show_toast(std::string(tr_u8("已加入歌单：", "Added to playlist: ")) + name, false);
      if (active_tab_ == MainTab::Mine) load_mine();
    }
  } else if (cmd >= 100 && cmd < 132) {
    size_t pidx = static_cast<size_t>(cmd - 100);
    if (pidx < user_store_.playlists.size()) {
      user_store_.add_to_playlist(user_store_.playlists[pidx].id, t);
      show_toast(std::string(tr_u8("已加入歌单：", "Added to playlist: ")) + user_store_.playlists[pidx].name, false);
      if (active_tab_ == MainTab::Mine) load_mine();
    }
  } else if (cmd == 5) {
    start_batch_download({t});
  } else if (cmd == 6) {
    std::string p = summary_.root_dir;
    if (!p.empty() && p.back() != '\\' && p.back() != '/') p += '\\';
    p += t.local_file();
    std::replace(p.begin(), p.end(), '/', '\\');
    auto sep = p.rfind('\\');
    std::string dir = (sep != std::string::npos) ? p.substr(0, sep) : summary_.root_dir;
    if (dir.size() == 2 && dir[1] == ':') dir += '\\';
    ShellExecuteW(hwnd_, L"open", utf8_to_wide(dir).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
  } else if (cmd == 7) {
    show_track_info(t);
  } else if (cmd == 8) {
    if (active_playlist_key_.rfind("_local:", 0) == 0 && lhit.index < static_cast<int>(user_store_.queue.size())) {
      user_store_.remove_from_playlist(active_playlist_key_.substr(7), user_store_.queue[static_cast<size_t>(lhit.index)].canonical_key());
    }
    active_queue_title_.clear(); player_.remove_from_queue(lhit.index); set_list_items(user_store_.queue, false); invalidate();
  } else if (cmd == 10) {
    confirm_delete_local_track(t);
  }
}

}  // namespace muziko
