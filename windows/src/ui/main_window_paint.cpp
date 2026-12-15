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
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_SEMI_BOLD, 15.5f, false, true, np_title_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_NORMAL, 13.5f, false, true, np_sub_fmt_)) {
    // fallback if needed
  }
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_NORMAL, 12.5f, false, true, np_sub_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_MEDIUM, 10.5f, true, true, np_tag_fmt_)) return false;
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, sub_brand_fmt_)) return false;
  if (sub_brand_fmt_) sub_brand_fmt_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
  if (!make_text_format(dw, DWRITE_FONT_WEIGHT_NORMAL, 13.0f, false, true, menu_fmt_)) return false;
  if (menu_fmt_) menu_fmt_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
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

  // 顶部标题栏 / 覆盖层统一顶栏
  brand_rc_ = {};
  lyric_area_rc_ = {};
  ov_back_rc_ = {};
  ov_seg_playing_rc_ = {};
  ov_seg_queue_rc_ = {};
  ov_menu_rc_ = {};
  np_stage_rc_ = {};
  np_dl_rc_ = {};
  np_info_rc_ = {};
  np_fav_rc_ = {};
  for (auto& trc : np_tile_rc_) trc = {};
  q_filter_all_rc_ = {};
  q_filter_unplayed_rc_ = {};

  auto draw_top_circle_btn = [&](D2D1_RECT_F rc, IconKind ico, float ico_sz, bool hov) {
    brush->SetColor(hov ? theme_.surface_hover
                        : D2D1::ColorF(theme_.text_primary.r, theme_.text_primary.g, theme_.text_primary.b,
                                       theme_.is_dark ? 0.035f : 0.028f));
    dc->FillRoundedRectangle(D2D1::RoundedRect(rc, 18.0f, 18.0f), brush);
    brush->SetColor(hov ? theme_.text_primary : theme_.text_secondary);
    dock_.icons().draw(dc, brush, rc, ico, ico_sz);
  };

  if (overlay_ == OverlayMode::None) {
    std::wstring brand_txt = tr(L"众乐乐", L"Muziko");
    float txt_w = 62.0f;
    Microsoft::WRL::ComPtr<IDWriteTextLayout> blay;
    if (SUCCEEDED(dw->CreateTextLayout(brand_txt.c_str(), static_cast<UINT32>(brand_txt.size()),
                                       title_fmt, 200.0f, 36.0f, blay.GetAddressOf())) && blay) {
      DWRITE_TEXT_METRICS tm{};
      if (SUCCEEDED(blay->GetMetrics(&tm))) txt_w = std::ceil(tm.widthIncludingTrailingWhitespace) + 4.0f;
    }
    brand_rc_ = D2D1::RectF(14.0f, 9.0f, 18.0f + 28.0f + 8.0f + txt_w + 8.0f, 45.0f);
    if (brand_hover_) {
      brush->SetColor(theme_.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(brand_rc_, 10.0f, 10.0f), brush);
    }
    // 三音符品牌图标 (28x28)
    D2D1_RECT_F badge_rc{18.0f, 13.0f, 46.0f, 41.0f};
    brush->SetColor(theme_.accent);
    dc->FillRoundedRectangle(D2D1::RoundedRect(badge_rc, 8.0f, 8.0f), brush);
    brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.96f));
    // 3 音符柱/符头
    dc->FillRoundedRectangle(D2D1::RoundedRect({23.0f, 22.0f, 25.8f, 34.0f}, 1.4f, 1.4f), brush);
    dc->FillRoundedRectangle(D2D1::RoundedRect({30.6f, 18.5f, 33.4f, 34.0f}, 1.4f, 1.4f), brush);
    dc->FillRoundedRectangle(D2D1::RoundedRect({38.2f, 20.5f, 41.0f, 32.5f}, 1.4f, 1.4f), brush);
    dc->DrawLine(D2D1::Point2F(24.4f, 22.5f), D2D1::Point2F(39.6f, 20.0f), brush, 2.2f);

    brush->SetColor(brand_hover_ ? theme_.accent : theme_.text_primary);
    dc->DrawText(brand_txt.c_str(), static_cast<UINT32>(brand_txt.size()),
                 title_fmt, D2D1::RectF(54.0f, 9.0f, brand_rc_.right - 4.0f, 45.0f), brush);
    if (has_visible_update()) {
      D2D1_POINT_2F dot_c = D2D1::Point2F(brand_rc_.right - 5.0f, brand_rc_.top + 7.0f);
      brush->SetColor(theme_.bg);
      dc->FillEllipse(D2D1::Ellipse(dot_c, 4.6f, 4.6f), brush);
      brush->SetColor(theme_.accent);
      dc->FillEllipse(D2D1::Ellipse(dot_c, 3.2f, 3.2f), brush);
    }
    if (w >= 800.0f && sub_brand_fmt_) {
      std::wstring tag = tr(L"独乐乐 · 不如众乐乐", L"One World · One Rhythm");
      brush->SetColor(theme_.text_secondary);
      dc->DrawText(tag.c_str(), static_cast<UINT32>(tag.size()), sub_brand_fmt_.Get(),
                   D2D1::RectF(brand_rc_.right + 8.0f, 10.0f, w - 70.0f, 44.0f), brush);
    }
    ov_menu_rc_ = D2D1::RectF(w - 54.0f, 9.0f, w - 18.0f, 45.0f);
    draw_top_circle_btn(ov_menu_rc_, IconKind::Menu, 18.0f, ov_top_hover_ == 4);
    if (has_visible_update()) {
      D2D1_POINT_2F dot_c = D2D1::Point2F(ov_menu_rc_.right - 6.0f, ov_menu_rc_.top + 6.0f);
      brush->SetColor(theme_.bg);
      dc->FillEllipse(D2D1::Ellipse(dot_c, 4.6f, 4.6f), brush);
      brush->SetColor(theme_.accent);
      dc->FillEllipse(D2D1::Ellipse(dot_c, 3.2f, 3.2f), brush);
    }
  } else {
    // 左侧 < 返回圆钮
    ov_back_rc_ = D2D1::RectF(18.0f, 9.0f, 54.0f, 45.0f);
    draw_top_circle_btn(ov_back_rc_, IconKind::Back, 17.5f, ov_top_hover_ == 1);

    // 中部双段胶囊切换：播放中 / 队列 (cur/total)
    size_t qn = user_store_.queue.size();
    int qi = user_store_.queue_index;
    std::wstring cnt = (qn > 0 && qi >= 0 && qi < static_cast<int>(qn))
                           ? (std::to_wstring(qi + 1) + L"/" + std::to_wstring(qn))
                           : std::to_wstring(qn);
    std::wstring play_lbl = tr(L"播放中", L"Playing");
    std::wstring queue_lbl = tr(L"队列 (", L"Queue (") + cnt + L")";

    float seg_w = std::clamp(w - 140.0f, 210.0f, 286.0f);
    float seg_l = (w - seg_w) * 0.5f;
    float seg_t = 10.0f, seg_b = 44.0f;
    D2D1_RECT_F pill_rc{seg_l, seg_t, seg_l + seg_w, seg_b};
    brush->SetColor(theme_.surface);
    dc->FillRoundedRectangle(D2D1::RoundedRect(pill_rc, 17.0f, 17.0f), brush);
    brush->SetColor(theme_.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(pill_rc, 17.0f, 17.0f), brush, 1.0f);

    float mid = seg_l + seg_w * 0.5f;
    ov_seg_playing_rc_ = D2D1::RectF(seg_l + 3.0f, seg_t + 3.0f, mid - 1.5f, seg_b - 3.0f);
    ov_seg_queue_rc_ = D2D1::RectF(mid + 1.5f, seg_t + 3.0f, seg_l + seg_w - 3.0f, seg_b - 3.0f);

    auto draw_seg = [&](D2D1_RECT_F rc, const std::wstring& lbl, bool active, bool hov) {
      if (active) {
        brush->SetColor(theme_.accent_soft);
        dc->FillRoundedRectangle(D2D1::RoundedRect(rc, 14.0f, 14.0f), brush);
      } else if (hov) {
        brush->SetColor(theme_.surface_hover);
        dc->FillRoundedRectangle(D2D1::RoundedRect(rc, 14.0f, 14.0f), brush);
      }
      brush->SetColor(active ? theme_.accent : (hov ? theme_.text_primary : theme_.text_secondary));
      dc->DrawText(lbl.c_str(), static_cast<UINT32>(lbl.size()), btn_fmt, rc, brush);
    };
    draw_seg(ov_seg_playing_rc_, play_lbl, overlay_ == OverlayMode::Lyrics, ov_top_hover_ == 2);
    draw_seg(ov_seg_queue_rc_, queue_lbl, overlay_ == OverlayMode::Queue, ov_top_hover_ == 3);

    // 队列页右侧显示队列操作 ☰ 圆钮
    if (overlay_ == OverlayMode::Queue && !user_store_.queue.empty()) {
      ov_menu_rc_ = D2D1::RectF(w - 54.0f, 9.0f, w - 18.0f, 45.0f);
      draw_top_circle_btn(ov_menu_rc_, IconKind::Menu, 18.0f, ov_top_hover_ == 4);
    }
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


  // 播客队列筛选芯片栏（显示全部 / 只看未听）
  if (queue_has_podcast_filter()) {
    float qy0 = kTopBarH + 4.0f, qy1 = kTopBarH + 32.0f;
    float qx = 18.0f;
    std::wstring all_lbl = tr(L"显示全部", L"Show All");
    std::wstring unp_lbl = tr(L"只看未听", L"Unplayed Only");
    float all_w = chip_width(all_lbl);
    float unp_w = chip_width(unp_lbl);
    q_filter_all_rc_ = D2D1::RectF(qx, qy0, qx + all_w, qy1);
    q_filter_unplayed_rc_ = D2D1::RectF(qx + all_w + 8.0f, qy0, qx + all_w + 8.0f + unp_w, qy1);
    auto draw_qchip = [&](D2D1_RECT_F crc, const std::wstring& lbl, bool sel, bool hov) {
      brush->SetColor(sel ? theme_.accent_soft : (hov ? theme_.surface_hover : theme_.surface));
      dc->FillRoundedRectangle(D2D1::RoundedRect(crc, 14.0f, 14.0f), brush);
      brush->SetColor(sel ? theme_.accent : (hov ? theme_.text_primary : theme_.text_secondary));
      dc->DrawText(lbl.c_str(), static_cast<UINT32>(lbl.size()), btn_fmt, crc, brush);
    };
    draw_qchip(q_filter_all_rc_, all_lbl, !queue_unplayed_only_, q_filter_hover_ == 1);
    draw_qchip(q_filter_unplayed_rc_, unp_lbl, queue_unplayed_only_, q_filter_hover_ == 2);
  }

  // 主体内容：沉浸播放页（宽屏 >=640 左封面+元信息+快捷操作+4宫格工具卡、右常驻歌词；窄屏 <640 封面↔歌词切换+下方完整控件）或虚拟化曲目列表
  slow_cancel_rc_ = {};
  dl_cancel_rc_ = {};
  if (overlay_ == OverlayMode::Lyrics) {
    D2D1_RECT_F rc = list_.bounds();
    rc.bottom = std::min(rc.bottom, dock_.bounds().top - 8.0f);
    float rc_w = rc.right - rc.left;
    const TrackItem* cur_tr = player_.current_track();
    bool is_live = cur_tr && cur_tr->kind == "radio";
    bool can_lrc = cur_tr && cur_tr->kind != "radio" && cur_tr->kind != "podcast";

    auto draw_rounded_cover = [&](D2D1_RECT_F cov_rc) {
      float side = cov_rc.right - cov_rc.left;
      float target_s = (player_.is_playing() || player_.is_buffering()) ? 1.0f : 0.94f;
      if (!np_cover_anim_ && target_s != np_cover_scale_) {
        np_cover_anim_ = true;
        SetTimer(hwnd_, kTimerRescan, 16, nullptr);
      }
      float inset = side * (1.0f - np_cover_scale_) * 0.5f;
      D2D1_RECT_F draw_rc{cov_rc.left + inset, cov_rc.top + inset, cov_rc.right - inset, cov_rc.bottom - inset};
      float rad = 16.0f * np_cover_scale_;
      ID2D1Bitmap* bmp = nullptr;
      if (cur_tr) {
        std::string pic_key = !player_.active_cover().empty()
                                  ? player_.active_cover()
                                  : (!cur_tr->pic.empty() ? cur_tr->pic : ((cur_tr->kind == "library" && cur_tr->has_cover) ? cur_tr->rid : std::string()));
        bmp = img_cache_.get_or_request(pic_key, cur_tr->kind == "library", true);
      }
      if (bmp) {
        Microsoft::WRL::ComPtr<ID2D1BitmapBrush> bmp_brush;
        if (SUCCEEDED(dc->CreateBitmapBrush(bmp, bmp_brush.GetAddressOf())) && bmp_brush) {
          auto bsz = bmp->GetSize();
          if (bsz.width > 0.0f && bsz.height > 0.0f) {
            bmp_brush->SetTransform(
                D2D1::Matrix3x2F::Scale((draw_rc.right - draw_rc.left) / bsz.width,
                                        (draw_rc.bottom - draw_rc.top) / bsz.height) *
                D2D1::Matrix3x2F::Translation(draw_rc.left, draw_rc.top));
            dc->FillRoundedRectangle(D2D1::RoundedRect(draw_rc, rad, rad), bmp_brush.Get());
          }
        } else {
          dc->DrawBitmap(bmp, draw_rc);
        }
      } else {
        draw_cover_placeholder(dc, brush, dock_.icons(), draw_rc, rad, cur_tr ? cur_tr->kind : "", theme_, true);
      }
    };

    auto draw_meta_and_controls = [&](float col_l, float col_r, float top_y) {
      // 1. 标题/歌手 + 右侧快捷图标行（下载/删除本地、曲目详情、收藏）
      bool can_dl = cur_tr && summary_.can_write_library() && cur_tr->is_downloadable();
      bool can_del = !can_dl && cur_tr && summary_.can_write_library() && cur_tr->kind == "library" && !cur_tr->local_file().empty();
      float btn_sz = 30.0f, btn_gap = 4.0f;
      float right_edge = col_r;
      if (cur_tr) {
        // 收藏按钮（最右）
        bool fav = is_live ? user_store_.is_radio_subscribed(cur_tr->canonical_key(), cur_tr->url)
                           : user_store_.is_favorite(cur_tr->canonical_key());
        np_fav_rc_ = D2D1::RectF(right_edge - btn_sz, top_y + 6.0f, right_edge, top_y + 6.0f + btn_sz);
        right_edge = np_fav_rc_.left - btn_gap;
        if (np_hover_btn_ == 3) {
          brush->SetColor(theme_.surface_hover);
          dc->FillRoundedRectangle(D2D1::RoundedRect(np_fav_rc_, 15.0f, 15.0f), brush);
        }
        brush->SetColor(fav ? theme_.accent : (np_hover_btn_ == 3 ? theme_.text_primary : theme_.text_secondary));
        dock_.icons().draw(dc, brush, np_fav_rc_, fav ? IconKind::HeartFill : IconKind::Heart, 16.5f);

        // 曲目详情按钮
        np_info_rc_ = D2D1::RectF(right_edge - btn_sz, top_y + 6.0f, right_edge, top_y + 6.0f + btn_sz);
        right_edge = np_info_rc_.left - btn_gap;
        if (np_hover_btn_ == 2) {
          brush->SetColor(theme_.surface_hover);
          dc->FillRoundedRectangle(D2D1::RoundedRect(np_info_rc_, 15.0f, 15.0f), brush);
        }
        brush->SetColor(np_hover_btn_ == 2 ? theme_.text_primary : theme_.text_secondary);
        dock_.icons().draw(dc, brush, np_info_rc_, IconKind::Info, 16.5f);

        // 下载或删除本地曲目按钮
        if (can_dl || can_del) {
          np_dl_rc_ = D2D1::RectF(right_edge - btn_sz, top_y + 6.0f, right_edge, top_y + 6.0f + btn_sz);
          right_edge = np_dl_rc_.left - btn_gap;
          bool disabled = can_dl && batch_dl_running_;
          if (np_hover_btn_ == 1 && !disabled) {
            brush->SetColor(theme_.surface_hover);
            dc->FillRoundedRectangle(D2D1::RoundedRect(np_dl_rc_, 15.0f, 15.0f), brush);
          }
          D2D1_COLOR_F col = can_del ? ((np_hover_btn_ == 1) ? theme_.danger : theme_.text_secondary)
                                     : ((np_hover_btn_ == 1 && !disabled) ? theme_.text_primary : theme_.text_secondary);
          if (disabled) col.a *= 0.38f;
          brush->SetColor(col);
          dock_.icons().draw(dc, brush, np_dl_rc_, can_dl ? IconKind::Download : IconKind::Trash, 16.0f);
        }
      }

      float text_r = std::max(col_l + 40.0f, right_edge - 4.0f);
      std::wstring t_title = cur_tr ? utf8_to_wide(cur_tr->title) : tr(L"未在播放", L"Not Playing");
      std::wstring t_sub = cur_tr
                               ? (utf8_to_wide(cur_tr->artist) + (player_.is_proxied() ? tr(L" · 代理", L" · Proxy") : L""))
                               : tr(L"选择曲目、播客或电台开始聆听", L"Select a track, podcast, or radio station");
      brush->SetColor(theme_.text_primary);
      dc->DrawText(t_title.c_str(), static_cast<UINT32>(t_title.size()), np_title_fmt_.Get(),
                   D2D1::RectF(col_l, top_y, text_r, top_y + 23.0f), brush);
      brush->SetColor(theme_.text_secondary);
      dc->DrawText(t_sub.c_str(), static_cast<UINT32>(t_sub.size()), np_sub_fmt_.Get(),
                   D2D1::RectF(col_l, top_y + 23.0f, text_r, top_y + 42.0f), brush);

      // 2. 最多 3 个元信息胶囊标签（音源/音质/VIP/格式或目录等）
      std::vector<std::wstring> tags;
      if (cur_tr) {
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
          std::string src_name = cur_tr->source.empty() ? std::string(tr_u8("音乐", "Music"))
                                                        : summary_.source_short_name(cur_tr->source);
          tags.push_back(utf8_to_wide(src_name));
          tags.push_back(utf8_to_wide(quality_label(user_store_.quality)));
          if (!cur_tr->vip_tag.empty()) tags.push_back(utf8_to_wide(cur_tr->vip_tag));
        }
        if (tags.size() > 3) tags.resize(3);
      }
      float tx = col_l;
      float ty = top_y + 48.0f;
      for (const auto& tag : tags) {
        if (tag.empty()) continue;
        float tw = 44.0f;
        Microsoft::WRL::ComPtr<IDWriteTextLayout> tlay;
        if (SUCCEEDED(dw->CreateTextLayout(tag.c_str(), static_cast<UINT32>(tag.size()),
                                           np_tag_fmt_.Get(), 130.0f, 20.0f, tlay.GetAddressOf())) && tlay) {
          DWRITE_TEXT_METRICS tm{};
          if (SUCCEEDED(tlay->GetMetrics(&tm))) tw = std::clamp(std::ceil(tm.widthIncludingTrailingWhitespace) + 16.0f, 34.0f, 128.0f);
        }
        if (tx + tw > col_r) {
          tw = col_r - tx;
          if (tw < 28.0f) break;
        }
        D2D1_RECT_F trc{tx, ty, tx + tw, ty + 20.0f};
        brush->SetColor(theme_.surface);
        dc->FillRoundedRectangle(D2D1::RoundedRect(trc, 6.0f, 6.0f), brush);
        brush->SetColor(theme_.border);
        dc->DrawRoundedRectangle(D2D1::RoundedRect(trc, 6.0f, 6.0f), brush, 0.75f);
        brush->SetColor(theme_.text_secondary);
        dc->DrawText(tag.c_str(), static_cast<UINT32>(tag.size()), np_tag_fmt_.Get(), trc, brush);
        tx += tw + 6.0f;
      }

      // 3. 4 宫格工具卡（播放模式、倍速、定时关闭含 1s 倒计时、加入歌单）
      float grid_y = top_y + 78.0f;
      float tile_gap = 6.0f;
      float tile_w = (col_r - col_l - tile_gap * 3.0f) * 0.25f;
      float tile_h = 52.0f;

      IconKind mode_ico = IconKind::Repeat;
      if (user_store_.play_mode == PlayMode::Single) mode_ico = IconKind::Repeat1;
      else if (user_store_.play_mode == PlayMode::Shuffle) mode_ico = IconKind::Shuffle;
      else if (user_store_.play_mode == PlayMode::Order) mode_ico = IconKind::Order;

      wchar_t spd_buf[16]{};
      double spd = player_.current_speed();
      if (is_live) wcscpy_s(spd_buf, L"1.0x");
      else if (std::fabs(spd - 1.25) < 0.02) wcscpy_s(spd_buf, L"1.25x");
      else swprintf_s(spd_buf, L"%.1fx", spd);

      int rem = player_.sleep_remaining_secs();
      std::wstring sleep_lbl = tr(L"睡眠定时", L"Sleep");
      if (rem > 0) {
        wchar_t sbuf[24]{};
        int m = rem / 60, s = rem % 60;
        swprintf_s(sbuf, L"%02d:%02d", m, s);
        sleep_lbl = sbuf;
      }

      struct ToolTileSpec {
        IconKind icon;
        std::wstring label;
        bool active;
        bool disabled;
      };
      ToolTileSpec tiles[4] = {
          {mode_ico, utf8_to_wide(play_mode_label(user_store_.play_mode)), user_store_.play_mode != PlayMode::List, false},
          {IconKind::Speed, spd_buf, !is_live && std::fabs(spd - 1.0) > 0.05, is_live},
          {IconKind::Sleep, sleep_lbl, rem > 0, false},
          {IconKind::PlaylistAdd, tr(L"加入歌单", L"Playlist"), false, !cur_tr || is_live},
      };

      for (int i = 0; i < 4; ++i) {
        float x0 = col_l + static_cast<float>(i) * (tile_w + tile_gap);
        D2D1_RECT_F trc{x0, grid_y, x0 + tile_w, grid_y + tile_h};
        np_tile_rc_[i] = trc;
        bool hov = (np_hover_btn_ == 10 + i) && !tiles[i].disabled;
        D2D1_COLOR_F bg = tiles[i].active ? theme_.accent_soft : (hov ? theme_.surface_hover : theme_.surface);
        if (tiles[i].disabled) bg.a *= 0.55f;
        brush->SetColor(bg);
        dc->FillRoundedRectangle(D2D1::RoundedRect(trc, 10.0f, 10.0f), brush);
        brush->SetColor(tiles[i].active ? theme_.accent : theme_.border);
        dc->DrawRoundedRectangle(D2D1::RoundedRect(trc, 10.0f, 10.0f), brush, tiles[i].active ? 1.0f : 0.75f);

        D2D1_COLOR_F fg = tiles[i].active ? theme_.accent : (hov ? theme_.text_primary : theme_.text_secondary);
        if (tiles[i].disabled) fg.a *= 0.36f;
        brush->SetColor(fg);
        D2D1_RECT_F irc{trc.left, trc.top + 6.0f, trc.right, trc.top + 28.0f};
        dock_.icons().draw(dc, brush, irc, tiles[i].icon, 16.0f);
        D2D1_RECT_F lrc{trc.left + 2.0f, trc.top + 29.0f, trc.right - 2.0f, trc.bottom - 4.0f};
        dc->DrawText(tiles[i].label.c_str(), static_cast<UINT32>(tiles[i].label.size()), np_tag_fmt_.Get(), lrc, brush);
      }
    };

    auto draw_lyrics_block = [&](D2D1_RECT_F area, bool surface_bg) {
      lyric_area_rc_ = area;
      const auto& lrc = player_.lyrics();
      if (lrc.empty()) {
        IconKind ik = IconKind::Music;
        std::wstring etitle = tr(L"未在播放", L"Not Playing");
        std::wstring esub = tr(L"从曲库、发现、播客或电台挑选内容开始聆听", L"Pick a track, podcast, or radio station to start");
        if (cur_tr) {
          if (cur_tr->kind == "radio") {
            ik = IconKind::Radio;
            etitle = tr(L"网络电台直播中", L"Live Radio Stream");
            esub = cur_tr->category.empty()
                       ? tr(L"实时音频流，无需歌词同步", L"Live audio stream")
                       : (utf8_to_wide(cur_tr->category) + tr(L" · 实时音频流，无需歌词同步", L" · Live audio stream"));
          } else if (cur_tr->kind == "podcast") {
            ik = IconKind::Podcast;
            etitle = tr(L"播客收听中", L"Listening to Podcast");
            esub = tr(L"自动记录收听进度，下次打开可断点续播", L"Progress is saved automatically for resume");
          } else if (!cur_tr->album.empty()) {
            ik = IconKind::Music;
            etitle = tr(L"暂无同步歌词", L"No synced lyrics");
            esub = tr(L"专辑：", L"Album: ") + utf8_to_wide(cur_tr->album);
          } else {
            ik = IconKind::Music;
            etitle = tr(L"暂无同步歌词", L"No synced lyrics");
            esub = tr(L"纯音乐或当前曲目暂未收录歌词", L"Instrumental or lyrics unavailable");
          }
        }
        float cx = (area.left + area.right) * 0.5f;
        float cy = (area.top + area.bottom) * 0.5f;
        D2D1_RECT_F box_rc{cx - 28.0f, cy - 56.0f, cx + 28.0f, cy};
        brush->SetColor(theme_.surface);
        dc->FillRoundedRectangle(D2D1::RoundedRect(box_rc, 16.0f, 16.0f), brush);
        brush->SetColor(theme_.border);
        dc->DrawRoundedRectangle(D2D1::RoundedRect(box_rc, 16.0f, 16.0f), brush, 1.0f);
        brush->SetColor(theme_.text_secondary);
        dock_.icons().draw(dc, brush, box_rc, ik, 22.0f, 1.75f);
        np_title_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        dc->DrawText(etitle.c_str(), static_cast<UINT32>(etitle.size()), np_title_fmt_.Get(),
                     D2D1::RectF(area.left + 16.0f, cy + 12.0f, area.right - 16.0f, cy + 36.0f), brush);
        np_title_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
        D2D1_COLOR_F sub_c = theme_.text_secondary;
        sub_c.a *= 0.8f;
        brush->SetColor(sub_c);
        np_sub_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        dc->DrawText(esub.c_str(), static_cast<UINT32>(esub.size()), np_sub_fmt_.Get(),
                     D2D1::RectF(area.left + 20.0f, cy + 38.0f, area.right - 20.0f, cy + 62.0f), brush);
        np_sub_fmt_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
      } else {
        int visible_rows = 4;
        int start = compute_lyric_start(area, lrc, nullptr, &visible_rows);
        int end = std::min(static_cast<int>(lrc.size()) - 1, start + visible_rows);
        float y = area.top + 16.0f;
        int cur_lrc = player_.active_lyric_idx();
        for (int i = start; i <= end && y + 34.0f <= area.bottom; ++i) {
          bool hl = (i == cur_lrc);
          bool hov = (i == lyric_hover_idx_);
          D2D1_RECT_F row_rc{area.left + 12.0f, y - 2.0f, area.right - 12.0f, y + 36.0f};
          if (hov) {
            brush->SetColor(theme_.surface_hover);
            dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, 10.0f, 10.0f), brush);
          }
          D2D1_COLOR_F col = hl ? theme_.lyric_active : (hov ? theme_.text_primary : theme_.text_secondary);
          if (!hl && !hov) col.a *= (cur_lrc >= 0 && (i == cur_lrc - 1 || i == cur_lrc + 1)) ? 0.7f : 0.4f;
          brush->SetColor(col);
          std::wstring wt = utf8_to_wide(lrc[static_cast<size_t>(i)].text);
          dc->DrawText(wt.c_str(), static_cast<UINT32>(wt.size()), hl ? lrc_active_fmt_.Get() : lrc_fmt_.Get(),
                       D2D1::RectF(area.left + 16.0f, y, area.right - 16.0f, y + 34.0f), brush);
          y += 38.0f;
        }
        // 上下边缘渐变淡出遮罩
        D2D1_COLOR_F solid = surface_bg ? theme_.surface : theme_.bg;
        D2D1_COLOR_F clear = solid;
        clear.a = 0.0f;
        float fade_h = std::min(28.0f, (area.bottom - area.top) * 0.18f);
        auto draw_vfade = [&](float y0, float y1, bool top_opaque, Microsoft::WRL::ComPtr<ID2D1LinearGradientBrush>& gb) {
          if (!gb) {
            D2D1_GRADIENT_STOP stops[2] = {{0.0f, top_opaque ? solid : clear}, {1.0f, top_opaque ? clear : solid}};
            Microsoft::WRL::ComPtr<ID2D1GradientStopCollection> col;
            if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 2, col.GetAddressOf())) && col) {
              dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({area.left, y0}, {area.left, y1}), col.Get(), gb.GetAddressOf());
            }
          }
          if (gb) {
            gb->SetStartPoint({area.left, y0});
            gb->SetEndPoint({area.left, y1});
            dc->FillRectangle(D2D1::RectF(area.left, y0, area.right, y1), gb.Get());
          }
        };
        if (fade_h > 4.0f) {
          draw_vfade(area.top, area.top + fade_h, true, lrc_fade_top_);
          draw_vfade(area.bottom - fade_h, area.bottom, false, lrc_fade_bot_);
        }
      }
    };

    bool is_wide = (w >= 640.0f);
    if (is_wide) {
      float left_w = std::clamp(rc_w * 0.46f, 278.0f, 368.0f);
      float col_l = rc.left + 14.0f;
      float col_r = rc.left + left_w - 8.0f;
      float col_w = col_r - col_l;
      float ah = rc.bottom - rc.top;
      float controls_h = 134.0f;
      float side = std::clamp(std::min(col_w - 8.0f, ah - controls_h - 20.0f), 110.0f, 236.0f);
      float stack_h = side + 12.0f + controls_h;
      float start_y = rc.top + std::max(6.0f, (ah - stack_h) * 0.5f);
      float cov_x = col_l + (col_w - side) * 0.5f;
      D2D1_RECT_F cov_rc{cov_x, start_y, cov_x + side, start_y + side};
      draw_rounded_cover(cov_rc);
      draw_meta_and_controls(col_l, col_r, cov_rc.bottom + 12.0f);
      draw_lyrics_block(D2D1::RectF(rc.left + left_w + 10.0f, rc.top, rc.right - 6.0f, rc.bottom), false);
    } else {
      float col_l = rc.left + 14.0f;
      float col_r = rc.right - 14.0f;
      float controls_h = 136.0f;
      float stage_b = std::max(rc.top + 120.0f, rc.bottom - controls_h - 10.0f);
      np_stage_rc_ = D2D1::RectF(col_l, rc.top + 4.0f, col_r, stage_b);
      if (lyrics_in_cover_ && can_lrc) {
        brush->SetColor(theme_.surface);
        dc->FillRoundedRectangle(D2D1::RoundedRect(np_stage_rc_, 14.0f, 14.0f), brush);
        draw_lyrics_block(np_stage_rc_, true);
      } else {
        float sw = np_stage_rc_.right - np_stage_rc_.left;
        float sh = np_stage_rc_.bottom - np_stage_rc_.top;
        float side = std::clamp(std::min(sw - 16.0f, sh - 12.0f), 100.0f, 220.0f);
        float cx = np_stage_rc_.left + (sw - side) * 0.5f;
        float cy = np_stage_rc_.top + (sh - side) * 0.5f;
        draw_rounded_cover(D2D1::RectF(cx, cy, cx + side, cy + side));
      }
      draw_meta_and_controls(col_l, col_r, stage_b + 8.0f);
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
    list_.render(dc, dw, img_cache_, theme_, active_key, &vips_, is_queue, show_badge, &user_store_.progress);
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

  paint_popup_menu(dc, brush);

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
  if (popup_menu_.open) {
    if (popup_menu_mouse_move(dip_x, dip_y)) invalidate(false);
    return;
  }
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

  if (queue_drag_pending_ && overlay_ == OverlayMode::Queue) {
    if (!queue_drag_active_ && std::fabs(dip_y - queue_drag_start_y_) >= 6.0f) {
      queue_drag_active_ = true;
    }
    if (queue_drag_active_) {
      auto lb = list_.bounds();
      if (dip_y < lb.top + 28.0f) list_.set_scroll_y(list_.scroll_y() - 10.0f);
      else if (dip_y > dock_.bounds().top - 28.0f) list_.set_scroll_y(list_.scroll_y() + 10.0f);
      queue_drag_target_ = list_.insertion_index_at_y(dip_y);
      list_.set_drag_state(queue_drag_from_, queue_drag_target_);
      invalidate(false);
    }
    return;
  }

  TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd_, 0};
  TrackMouseEvent(&tme);

  auto in_rc = [](const D2D1_RECT_F& r, float x, float y) {
    return r.right > r.left && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
  };

  bool ui_changed = false;
  bool new_brand_hov = (overlay_ == OverlayMode::None && in_rc(brand_rc_, dip_x, dip_y));
  if (new_brand_hov != brand_hover_) {
    brand_hover_ = new_brand_hov;
    ui_changed = true;
  }
  int new_ov_hov = 0;
  if (in_rc(ov_back_rc_, dip_x, dip_y)) new_ov_hov = 1;
  else if (in_rc(ov_seg_playing_rc_, dip_x, dip_y)) new_ov_hov = 2;
  else if (in_rc(ov_seg_queue_rc_, dip_x, dip_y)) new_ov_hov = 3;
  else if (in_rc(ov_menu_rc_, dip_x, dip_y)) new_ov_hov = 4;
  if (new_ov_hov != ov_top_hover_) {
    ov_top_hover_ = new_ov_hov;
    ui_changed = true;
  }

  int new_np_hov = 0;
  if (overlay_ == OverlayMode::Lyrics) {
    if (in_rc(np_dl_rc_, dip_x, dip_y)) new_np_hov = 1;
    else if (in_rc(np_info_rc_, dip_x, dip_y)) new_np_hov = 2;
    else if (in_rc(np_fav_rc_, dip_x, dip_y)) new_np_hov = 3;
    else {
      for (int i = 0; i < 4; ++i) {
        if (in_rc(np_tile_rc_[i], dip_x, dip_y)) { new_np_hov = 10 + i; break; }
      }
    }
  }
  if (new_np_hov != np_hover_btn_) {
    np_hover_btn_ = new_np_hov;
    ui_changed = true;
  }

  int new_lrc_hov = -1;
  if (overlay_ == OverlayMode::Lyrics && !player_.lyrics().empty() && in_rc(lyric_area_rc_, dip_x, dip_y) && dip_y >= lyric_area_rc_.top + 16.0f) {
    const auto& lrc = player_.lyrics();
    int start = compute_lyric_start(lyric_area_rc_, lrc);
    int row = static_cast<int>((dip_y - (lyric_area_rc_.top + 16.0f)) / 38.0f);
    int idx = start + row;
    if (idx >= 0 && idx < static_cast<int>(lrc.size())) new_lrc_hov = idx;
  }
  if (new_lrc_hov != lyric_hover_idx_) {
    lyric_hover_idx_ = new_lrc_hov;
    ui_changed = true;
  }

  int new_qf_hov = 0;
  if (overlay_ == OverlayMode::Queue) {
    if (in_rc(q_filter_all_rc_, dip_x, dip_y)) new_qf_hov = 1;
    else if (in_rc(q_filter_unplayed_rc_, dip_x, dip_y)) new_qf_hov = 2;
  }
  if (new_qf_hov != q_filter_hover_) {
    q_filter_hover_ = new_qf_hov;
    ui_changed = true;
  }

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
    bool narrow = (d2d_.dip_width() < 640.0f);
    if (narrow && !lyrics_in_cover_) return;
    const auto& lrc = player_.lyrics();
    if (!lrc.empty()) {
      D2D1_RECT_F lrc_area = narrow ? np_stage_rc_ : rc;
      int max_start = 0;
      int start = compute_lyric_start(lrc_area, lrc, &max_start);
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

void MainWindow::on_lbutton_up() {
  if (dock_drag_ != DockDragMode::None) {
    dock_drag_ = DockDragMode::None;
    ReleaseCapture();
    invalidate(false);
    return;
  }
  if (queue_drag_pending_) {
    bool was_active = queue_drag_active_;
    int from_disp = queue_drag_from_;
    int target_disp = queue_drag_target_;
    ListHitAction hit_act = queue_drag_hit_action_;
    cancel_queue_drag();
    ReleaseCapture();
    if (overlay_ == OverlayMode::Queue) {
      if (was_active) {
        int real_from = queue_real_index(from_disp);
        int disp_count = static_cast<int>(queue_row_map_.size());
        if (real_from >= 0 && disp_count > 1) {
          int dest_disp = (target_disp > from_disp) ? (target_disp - 1) : target_disp;
          dest_disp = std::clamp(dest_disp, 0, disp_count - 1);
          int real_to = queue_real_index(dest_disp);
          if (real_to >= 0 && real_from != real_to && player_.move_queue_item(real_from, real_to)) {
            queue_sort_mode_.clear();
            rebuild_queue_list(false);
          }
        }
        invalidate(false);
      } else {
        int real_idx = queue_real_index(from_disp);
        if (real_idx >= 0) {
          if (hit_act == ListHitAction::PlayCover) {
            if (real_idx == user_store_.queue_index) player_.toggle_play();
            else player_.play_index(real_idx);
          } else if (hit_act == ListHitAction::PlayRow) {
            if (real_idx == user_store_.queue_index) {
              if (player_.is_playing() || player_.is_buffering()) open_overlay_lyrics(false);
              else player_.play();
            } else {
              player_.play_index(real_idx);
            }
          }
        }
      }
    }
  }
}

void MainWindow::on_lbutton_down(float dip_x, float dip_y) {
  float w = d2d_.dip_width();
  auto in_rc = [](const D2D1_RECT_F& r, float x, float y) {
    return r.right > r.left && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
  };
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

  // 顶栏按钮命中：品牌设置、返回、播放中/队列分段切换、右侧 ☰ 菜单
  if (overlay_ == OverlayMode::None && in_rc(brand_rc_, dip_x, dip_y)) {
    search_history_open_ = false;
    if (GetFocus() == search_edit_) SetFocus(hwnd_);
    on_command(kCmdAbout);
    return;
  }
  if (in_rc(ov_back_rc_, dip_x, dip_y)) {
    close_overlay();
    return;
  }
  if (in_rc(ov_seg_playing_rc_, dip_x, dip_y)) {
    if (overlay_ == OverlayMode::Lyrics) {
      if (lyrics_in_cover_) { lyrics_in_cover_ = false; invalidate(false); }
    } else {
      open_overlay_lyrics(false);
    }
    return;
  }
  if (in_rc(ov_seg_queue_rc_, dip_x, dip_y)) {
    if (overlay_ != OverlayMode::Queue) open_overlay_queue(true);
    return;
  }
  if (in_rc(ov_menu_rc_, dip_x, dip_y)) {
    search_history_open_ = false;
    if (GetFocus() == search_edit_) SetFocus(hwnd_);
    POINT pt{static_cast<LONG>((w - 18.0f) * d2d_.dpi() / 96.0f),
             static_cast<LONG>(48.0f * d2d_.dpi() / 96.0f)};
    ClientToScreen(hwnd_, &pt);
    open_header_menu(pt);
    return;
  }

  // 播客队列筛选芯片命中
  if (overlay_ == OverlayMode::Queue) {
    if (in_rc(q_filter_all_rc_, dip_x, dip_y)) {
      if (queue_unplayed_only_) {
        queue_unplayed_only_ = false;
        rebuild_queue_list(false);
        invalidate(false);
      }
      return;
    }
    if (in_rc(q_filter_unplayed_rc_, dip_x, dip_y)) {
      if (!queue_unplayed_only_) {
        queue_unplayed_only_ = true;
        rebuild_queue_list(false);
        invalidate(false);
      }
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
        close_overlay();
      } else {
        const TrackItem* tr_cur = player_.current_track();
        bool has_cover = !player_.active_cover().empty() ||
                         (tr_cur && (!tr_cur->pic.empty() || (tr_cur->kind == "library" && tr_cur->has_cover)));
        open_overlay_lyrics(!has_cover);
      }
      return;
    }
    case DockHitAction::ToggleLyrics: {
      const TrackItem* tr_cur = player_.current_track();
      if (!tr_cur || tr_cur->kind == "radio" || tr_cur->kind == "podcast") return;
      if (overlay_ == OverlayMode::Lyrics) close_overlay();
      else open_overlay_lyrics(true);
      return;
    }
    case DockHitAction::ToggleQueue:
      if (overlay_ == OverlayMode::Queue) close_overlay();
      else open_overlay_queue(true);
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

  // 沉浸播放页命中：快捷图标行、4 宫格工具卡、宽屏右侧歌词点击跳转、窄屏封面↔歌词切换
  if (overlay_ == OverlayMode::Lyrics) {
    const TrackItem* cur_tr = player_.current_track();
    if (cur_tr) {
      if (in_rc(np_dl_rc_, dip_x, dip_y)) {
        if (summary_.can_write_library()) {
          if (cur_tr->is_downloadable()) {
            if (!batch_dl_running_) start_batch_download({*cur_tr});
          } else if (cur_tr->kind == "library" && !cur_tr->local_file().empty()) {
            confirm_delete_local_track(*cur_tr);
          }
        }
        return;
      }
      if (in_rc(np_info_rc_, dip_x, dip_y)) {
        show_track_info(*cur_tr);
        return;
      }
      if (in_rc(np_fav_rc_, dip_x, dip_y)) {
        toggle_track_favorite(*cur_tr);
        invalidate(false);
        return;
      }
    }
    if (in_rc(np_tile_rc_[0], dip_x, dip_y)) {
      player_.cycle_play_mode();
      invalidate(false);
      return;
    }
    if (in_rc(np_tile_rc_[1], dip_x, dip_y)) {
      if (!cur_tr || cur_tr->kind != "radio") {
        player_.cycle_speed();
        invalidate(false);
      }
      return;
    }
    if (in_rc(np_tile_rc_[2], dip_x, dip_y)) {
      player_.cycle_sleep_timer();
      last_sleep_rem_secs_ = player_.sleep_remaining_secs();
      invalidate(false);
      return;
    }
    if (in_rc(np_tile_rc_[3], dip_x, dip_y)) {
      if (cur_tr && cur_tr->kind != "radio") {
        POINT pt{static_cast<LONG>(np_tile_rc_[3].left * d2d_.dpi() / 96.0f),
                 static_cast<LONG>(np_tile_rc_[3].bottom * d2d_.dpi() / 96.0f)};
        ClientToScreen(hwnd_, &pt);
        open_add_to_playlist_menu(*cur_tr, pt);
      }
      return;
    }

    D2D1_RECT_F rc = list_.bounds();
    rc.bottom = std::min(rc.bottom, dock_.bounds().top - 8.0f);
    float rc_w = rc.right - rc.left;
    bool is_wide = (w >= 640.0f);
    bool can_lrc = cur_tr && cur_tr->kind != "radio" && cur_tr->kind != "podcast";
    if (is_wide) {
      float left_w = std::clamp(rc_w * 0.46f, 278.0f, 368.0f);
      float lrc_left = rc.left + left_w + 10.0f;
      const auto& lrc = player_.lyrics();
      if (!lrc.empty() && dip_x >= lrc_left && dip_x <= rc.right && dip_y >= rc.top + 16.0f && dip_y <= rc.bottom) {
        int start = compute_lyric_start(rc, lrc);
        int row = static_cast<int>((dip_y - (rc.top + 16.0f)) / 38.0f);
        int idx = start + row;
        if (idx >= 0 && idx < static_cast<int>(lrc.size())) {
          lyric_manual_until_ms_ = 0;
          player_.seek(lrc[static_cast<size_t>(idx)].time_sec);
          return;
        }
      }
    } else if (in_rc(np_stage_rc_, dip_x, dip_y)) {
      if (!lyrics_in_cover_) {
        if (can_lrc) {
          lyrics_in_cover_ = true;
          invalidate(false);
        }
        return;
      }
      const auto& lrc = player_.lyrics();
      if (!lrc.empty() && dip_y >= np_stage_rc_.top + 16.0f) {
        int start = compute_lyric_start(np_stage_rc_, lrc);
        int row = static_cast<int>((dip_y - (np_stage_rc_.top + 16.0f)) / 38.0f);
        int idx = start + row;
        if (idx >= 0 && idx < static_cast<int>(lrc.size())) {
          lyric_manual_until_ms_ = 0;
          player_.seek(lrc[static_cast<size_t>(idx)].time_sec);
          return;
        }
      }
      lyrics_in_cover_ = false;
      invalidate(false);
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
    if (overlay_ == OverlayMode::Queue) {
      if (lhit.action == ListHitAction::RowAction) {
        remove_queue_item_at(queue_real_index(lhit.index));
      } else if (lhit.action == ListHitAction::DragHandle ||
                 lhit.action == ListHitAction::PlayCover ||
                 lhit.action == ListHitAction::PlayRow) {
        queue_drag_pending_ = true;
        queue_drag_active_ = (lhit.action == ListHitAction::DragHandle);
        queue_drag_from_ = lhit.index;
        queue_drag_target_ = lhit.index;
        queue_drag_start_y_ = dip_y;
        queue_drag_hit_action_ = lhit.action;
        SetCapture(hwnd_);
        if (queue_drag_active_) {
          list_.set_drag_state(queue_drag_from_, queue_drag_target_);
          invalidate(false);
        }
      }
      return;
    }
    const TrackItem& t = list_.items()[static_cast<size_t>(lhit.index)];
    if (lhit.action == ListHitAction::PlayCover) {
      if (t.kind == "podcast_feed") {
        open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source}, false);
      } else if (t.kind == "playlist") {
        open_collection_item(t, false);
      } else {
        auto cur = player_.current_track();
        if (cur && cur->canonical_key() == t.canonical_key()) player_.toggle_play();
        else if (t.kind == "radio") { clear_queue_context(); player_.play_list({t}, 0); }
        else if (player_.play_insert_next(t)) active_queue_title_.clear();
      }
    } else if (lhit.action == ListHitAction::RowAction) {
      on_rbutton_up(dip_x, dip_y, true);
    } else if (lhit.action == ListHitAction::PlayRow) {
      if (t.kind == "podcast_feed") {
        open_podcast_feed({t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source}, true);
      } else if (t.kind == "playlist") {
        open_collection_item(t, true);
      } else {
        auto cur = player_.current_track();
        if (cur && cur->canonical_key() == t.canonical_key()) {
          if (player_.is_playing() || player_.is_buffering()) {
            open_overlay_lyrics(false);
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
  dialogs::TrackInfoOptions opts;
  const TrackItem* cur = player_.current_track();
  bool is_cur = cur && cur->canonical_key() == t.canonical_key();
  opts.playback_url = t.url;
  opts.is_proxied = is_cur && player_.is_proxied();
  opts.has_quality = (t.kind == "online");
  opts.quality = user_store_.quality;
  opts.on_copy = [this](const std::string& s) { copy_to_clipboard(s); };
  dialogs::show_track_info(hwnd_, t, opts);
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
  int hit_idx = lhit.index;
  POINT pt{};
  GetCursorPos(&pt);
  std::vector<PopupMenuItem> items;
  auto add_sep = [&]() {
    if (!items.empty() && !items.back().is_separator) {
      PopupMenuItem sep;
      sep.is_separator = true;
      items.push_back(std::move(sep));
    }
  };

  if (t.kind == "podcast_feed") {
    bool sub = user_store_.is_podcast_subscribed(t.url);
    PodcastFeed feed{t.rid.empty() ? t.url : t.rid, t.title, t.category.empty() ? tr_u8("播客", "Podcast") : t.category, t.url, t.pic, t.source};
    items.push_back({false, false, false, false, tr(L"立即播放", L"Play Now"), L"", [this, feed]() { open_podcast_feed(feed, false); }});
    if (summary_.can_write_library()) {
      items.push_back({false, false, false, false, tr(L"下载频道", L"Download Show"), L"", [this, feed]() {
        run_bg_task([this, fid = feed.id, furl = feed.url]() -> std::function<void()> {
          MuzikoClient cli; PodcastFeed dummy; std::vector<TrackItem> eps; std::string err;
          cli.fetch_podcast_episodes(fid, furl, dummy, eps, err);
          return [this, eps = std::move(eps), err]() mutable {
            if (!err.empty() || eps.empty()) show_toast(err.empty() ? tr_u8("该播客暂无内容", "No episodes available") : err, !err.empty());
            else start_batch_download(std::move(eps));
          };
        });
      }});
    }
    items.push_back({false, false, false, false, sub ? tr(L"取消订阅", L"Unfollow") : tr(L"订阅频道", L"Follow"), L"", [this, feed]() {
      bool added = user_store_.toggle_podcast_sub(feed);
      show_toast(added ? (std::string(tr_u8("已订阅：", "Followed: ")) + feed.name) : (std::string(tr_u8("已取消订阅：", "Unfollowed: ")) + feed.name), false);
      if (active_tab_ == MainTab::Mine && mine_sub_ == MineSubTab::Podcast) load_mine();
      else invalidate();
    }});
    if (!t.url.empty()) {
      items.push_back({false, false, false, false, tr(L"复制链接", L"Copy Link"), L"", [this, url = t.url]() { copy_to_clipboard(url); }});
    }
    open_popup_menu(pt, align_right, std::move(items));
    return;
  }

  if (t.kind == "playlist") {
    bool is_libdir = (t.source == "_libdir");
    bool is_local = (t.source == "_local");
    std::optional<PlaylistInfo> local_pl;
    if (is_local) {
      for (const auto& p : user_store_.playlists) if (p.id == t.rid) { local_pl = p; break; }
    }
    items.push_back({false, false, false, false, tr(L"立即播放", L"Play Now"), L"", [this, t]() { open_collection_item(t, false); }});
    if (is_libdir && !summary_.is_remote() && !summary_.root_dir.empty()) {
      items.push_back({false, false, false, false, tr(L"打开目录", L"Open Folder"), L"", [this, rid = t.rid]() {
        if (summary_.root_dir.empty()) return;
        std::string p = (rid.empty() || rid == "." || rid == "*") ? summary_.root_dir : (summary_.root_dir + "\\" + rid);
        std::replace(p.begin(), p.end(), '/', '\\');
        ShellExecuteW(hwnd_, L"open", utf8_to_wide(p).c_str(), nullptr, nullptr, SW_SHOWNORMAL);
      }});
    }
    bool has_dl = !is_libdir && summary_.can_write_library() &&
        (!is_local || (local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.is_downloadable(); })));
    if (has_dl) {
      items.push_back({false, false, false, false, tr(L"下载歌单", L"Download Playlist"), L"", [this, t, local_pl]() {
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
      }});
    }
    bool is_online_pl = !is_local && !is_libdir;
    if (is_online_pl) {
      items.push_back({false, false, false, false, tr(L"存为歌单", L"Save as Playlist"), L"", [this, t]() {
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
      }});
    }
    auto exp_srcs = exportable_playlist_sources();
    if (is_online_pl) exp_srcs.erase(std::remove(exp_srcs.begin(), exp_srcs.end(), t.source), exp_srcs.end());
    bool can_push = !exporting_ && !exp_srcs.empty() &&
        ((local_pl && std::any_of(local_pl->items.begin(), local_pl->items.end(), [](const TrackItem& x) { return x.kind != "radio" && x.kind != "podcast"; })) ||
         (is_libdir && !is_podcast_dir(t.rid)) || is_online_pl);
    if (can_push) {
      add_sep();
      for (const auto& src : exp_srcs) {
        items.push_back({false, false, false, false,
                         utf8_to_wide(std::string(tr_u8("推至", "Push to ")) + provider_short_name(src)), L"",
                         [this, src, is_libdir, local_pl, t]() {
                           if (is_libdir) export_playlist_async(src, "", {}, t.rid);
                           else if (local_pl) export_playlist_async(src, local_pl->name, local_pl->items, "");
                           else export_playlist_async(src, t.title, {}, "", t.source, t.rid);
                         }});
      }
    }
    if (local_pl) {
      add_sep();
      items.push_back({false, false, false, false, tr(L"重新命名", L"Rename"), L"", [this, local_pl]() {
        std::string next_name;
        if (dialogs::prompt_text(hwnd_, tr(L"重新命名歌单", L"Rename Playlist"), L"", local_pl->name, false, next_name, false, tr(L"歌单名称", L"Playlist name")) && !next_name.empty()) {
          if (!user_store_.rename_playlist(local_pl->id, next_name)) show_toast(tr_u8("已存在同名歌单", "Playlist with the same name already exists"), true);
          else load_mine();
        }
      }});
      items.push_back({false, false, false, true, tr(L"删除歌单", L"Delete"), L"", [this, local_pl]() {
        if (dialogs::confirm_action(hwnd_, tr(L"删除歌单", L"Delete Playlist"), utf8_to_wide(std::string(tr_u8("确定删除歌单「", "Delete playlist \"")) + local_pl->name + tr_u8("」吗？", "\"?")))) {
          user_store_.delete_playlist(local_pl->id);
          load_mine();
        }
      }});
    }
    open_popup_menu(pt, align_right, std::move(items));
    return;
  }

  bool is_radio = (t.kind == "radio");
  bool fav = is_radio ? user_store_.is_radio_subscribed(t.canonical_key(), t.url) : user_store_.is_favorite(t.canonical_key());
  const wchar_t* fav_label = is_radio ? tr(L"收藏电台", L"Favorite") : tr(L"加入收藏", L"Favorite");
  items.push_back({false, false, false, false, tr(L"立即播放", L"Play Now"), L"", [this, hit_idx]() { play_list_row(hit_idx); }});
  if (overlay_ != OverlayMode::Queue && !is_radio) {
    items.push_back({false, false, false, false, tr(L"下一首播", L"Play Next"), L"", [this, t]() {
      if (player_.enqueue_next(t)) active_queue_title_.clear();
      invalidate();
    }});
  }
  items.push_back({false, false, false, false, fav ? tr(L"取消收藏", L"Unfavorite") : fav_label, L"", [this, t]() { toggle_track_favorite(t); }});
  if (!is_radio) {
    items.push_back({false, false, false, false, tr(L"加入歌单", L"Add to Playlist"), L"", [this, t, pt]() { open_add_to_playlist_menu(t, pt); }});
  }
  if (summary_.can_write_library() && t.is_downloadable()) {
    items.push_back({false, false, false, false, t.kind == "podcast" ? tr(L"下载单集", L"Download Episode") : tr(L"下载歌曲", L"Download Track"), L"", [this, t]() { start_batch_download({t}); }});
  }
  if (t.kind == "library" && !summary_.is_remote() && !summary_.root_dir.empty() && !t.local_file().empty()) {
    items.push_back({false, false, false, false, tr(L"打开目录", L"Open Folder"), L"", [this, t]() {
      std::string p = summary_.root_dir;
      if (!p.empty() && p.back() != '\\' && p.back() != '/') p += '\\';
      p += t.local_file();
      std::replace(p.begin(), p.end(), '/', '\\');
      std::wstring args = L"/select,\"" + utf8_to_wide(p) + L"\"";
      ShellExecuteW(nullptr, L"open", L"explorer.exe", args.c_str(), nullptr, SW_SHOWNORMAL);
    }});
  }
  add_sep();
  items.push_back({false, false, false, false, tr(L"曲目详情", L"Track Info"), L"", [this, t]() { show_track_info(t); }});
  if (overlay_ == OverlayMode::Queue) {
    add_sep();
    items.push_back({false, false, false, true, tr(L"移出队列", L"Remove from Queue"), L"", [this, hit_idx]() { remove_queue_item_at(queue_real_index(hit_idx)); }});
  } else if (summary_.can_write_library() && t.kind == "library" && !t.local_file().empty()) {
    add_sep();
    items.push_back({false, false, false, true, tr(L"从曲库删除", L"Delete from Library"), L"", [this, t]() { confirm_delete_local_track(t); }});
  }
  open_popup_menu(pt, align_right, std::move(items));
}

namespace {

constexpr float kMenuPadY = 6.0f;
constexpr float kMenuItemH = 34.0f;
constexpr float kMenuSepH = 9.0f;

}  // namespace

void MainWindow::open_popup_menu(POINT screen_pt, bool align_right, std::vector<PopupMenuItem> items) {
  if (items.empty() || !hwnd_) {
    close_popup_menu();
    return;
  }
  POINT client_pt = screen_pt;
  ScreenToClient(hwnd_, &client_pt);
  float scale = 96.0f / d2d_.dpi();
  float ax = static_cast<float>(client_pt.x) * scale;
  float ay = static_cast<float>(client_pt.y) * scale;
  float win_w = d2d_.dip_width();
  float win_h = d2d_.dip_height();

  float max_lbl_w = 120.0f;
  IDWriteFactory1* dw = d2d_.dwrite();
  if (dw && ensure_paint_resources() && menu_fmt_) {
    for (const auto& it : items) {
      if (it.is_separator) continue;
      Microsoft::WRL::ComPtr<IDWriteTextLayout> lay;
      if (SUCCEEDED(dw->CreateTextLayout(it.label.c_str(), static_cast<UINT32>(it.label.size()),
                                         menu_fmt_.Get(), 320.0f, 32.0f, lay.GetAddressOf())) && lay) {
        DWRITE_TEXT_METRICS tm{};
        if (SUCCEEDED(lay->GetMetrics(&tm))) {
          float extra = it.badge.empty() ? 0.0f : (static_cast<float>(it.badge.size()) * 8.0f + 22.0f);
          max_lbl_w = std::max(max_lbl_w, std::ceil(tm.widthIncludingTrailingWhitespace) + 46.0f + extra);
        }
      }
    }
  }
  float menu_w = std::clamp(max_lbl_w, 164.0f, std::min(300.0f, std::max(164.0f, win_w - 16.0f)));
  float total_h = kMenuPadY * 2.0f;
  for (const auto& it : items) total_h += it.is_separator ? kMenuSepH : kMenuItemH;
  float max_h = std::max(120.0f, win_h - 24.0f);
  float menu_h = std::min(total_h, max_h);

  float left = align_right ? (ax - menu_w) : ax;
  float top = ay;
  if (left + menu_w > win_w - 8.0f) left = win_w - 8.0f - menu_w;
  if (left < 8.0f) left = 8.0f;
  if (top + menu_h > win_h - 8.0f) {
    if (ay - menu_h >= 8.0f) top = ay - menu_h;
    else top = win_h - 8.0f - menu_h;
  }
  if (top < 8.0f) top = 8.0f;

  popup_menu_.open = true;
  popup_menu_.rect = D2D1::RectF(left, top, left + menu_w, top + menu_h);
  popup_menu_.items = std::move(items);
  popup_menu_.hover_idx = -1;
  popup_menu_.scroll_y = 0.0f;
  popup_menu_.max_scroll = std::max(0.0f, total_h - menu_h);
  invalidate(false);
}

void MainWindow::close_popup_menu() {
  if (!popup_menu_.open) return;
  popup_menu_.open = false;
  popup_menu_.items.clear();
  popup_menu_.hover_idx = -1;
  popup_menu_.scroll_y = 0.0f;
  popup_menu_.max_scroll = 0.0f;
}

bool MainWindow::popup_menu_mouse_move(float dip_x, float dip_y) {
  if (!popup_menu_.open) return false;
  const D2D1_RECT_F& r = popup_menu_.rect;
  int next_hov = -1;
  if (dip_x >= r.left && dip_x <= r.right && dip_y >= r.top && dip_y <= r.bottom) {
    float y = r.top + kMenuPadY - popup_menu_.scroll_y;
    for (int i = 0; i < static_cast<int>(popup_menu_.items.size()); ++i) {
      const auto& it = popup_menu_.items[static_cast<size_t>(i)];
      float ih = it.is_separator ? kMenuSepH : kMenuItemH;
      if (!it.is_separator && !it.disabled && dip_y >= y && dip_y < y + ih) {
        next_hov = i;
        break;
      }
      y += ih;
    }
  }
  if (next_hov != popup_menu_.hover_idx) {
    popup_menu_.hover_idx = next_hov;
    return true;
  }
  return false;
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
  const D2D1_RECT_F& r = popup_menu_.rect;
  if (dip_x < r.left || dip_x > r.right || dip_y < r.top || dip_y > r.bottom) {
    close_popup_menu();
    invalidate(false);
    return true;
  }
  float y = r.top + kMenuPadY - popup_menu_.scroll_y;
  for (size_t i = 0; i < popup_menu_.items.size(); ++i) {
    const auto& it = popup_menu_.items[i];
    float ih = it.is_separator ? kMenuSepH : kMenuItemH;
    if (!it.is_separator && !it.disabled && dip_y >= y && dip_y < y + ih) {
      auto fn = it.on_click;
      close_popup_menu();
      invalidate(false);
      if (fn) fn();
      return true;
    }
    y += ih;
  }
  return true;
}

void MainWindow::paint_popup_menu(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush) {
  if (!popup_menu_.open || popup_menu_.items.empty() || !menu_fmt_) return;
  const D2D1_RECT_F& pr = popup_menu_.rect;
  D2D1_RECT_F sh{pr.left, pr.top + 4.0f, pr.right, pr.bottom + 5.0f};
  brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, theme_.is_dark ? 0.42f : 0.14f));
  dc->FillRoundedRectangle(D2D1::RoundedRect(sh, 13.0f, 13.0f), brush);

  brush->SetColor(theme_.card);
  dc->FillRoundedRectangle(D2D1::RoundedRect(pr, 12.0f, 12.0f), brush);
  brush->SetColor(theme_.border);
  dc->DrawRoundedRectangle(D2D1::RoundedRect(pr, 12.0f, 12.0f), brush, 1.0f);

  dc->PushAxisAlignedClip(D2D1::RectF(pr.left + 1.0f, pr.top + 2.0f, pr.right - 1.0f, pr.bottom - 2.0f),
                          D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
  float y = pr.top + kMenuPadY - popup_menu_.scroll_y;
  bool any_checked = false;
  for (const auto& it : popup_menu_.items) if (it.checked) { any_checked = true; break; }

  for (int i = 0; i < static_cast<int>(popup_menu_.items.size()); ++i) {
    const auto& it = popup_menu_.items[static_cast<size_t>(i)];
    float ih = it.is_separator ? kMenuSepH : kMenuItemH;
    if (y + ih >= pr.top && y <= pr.bottom) {
      if (it.is_separator) {
        brush->SetColor(theme_.border);
        float ly = y + kMenuSepH * 0.5f;
        dc->DrawLine(D2D1::Point2F(pr.left + 12.0f, ly), D2D1::Point2F(pr.right - 12.0f, ly), brush, 1.0f);
      } else {
        D2D1_RECT_F row_rc{pr.left + 6.0f, y + 1.0f, pr.right - 6.0f, y + kMenuItemH - 1.0f};
        if (i == popup_menu_.hover_idx && !it.disabled) {
          brush->SetColor(theme_.surface_hover);
          dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, 7.0f, 7.0f), brush);
        }
        float text_l = row_rc.left + (any_checked ? 26.0f : 12.0f);
        if (it.checked) {
          brush->SetColor(theme_.accent);
          const wchar_t* chk = L"✓";
          dc->DrawText(chk, 1, btn_fmt_.Get(), D2D1::RectF(row_rc.left + 4.0f, row_rc.top, row_rc.left + 24.0f, row_rc.bottom), brush);
        }
        float text_r = row_rc.right - 10.0f;
        if (!it.badge.empty()) {
          float bw = std::clamp(static_cast<float>(it.badge.size()) * 8.0f + 12.0f, 26.0f, 64.0f);
          D2D1_RECT_F brc{row_rc.right - 8.0f - bw, row_rc.top + 6.0f, row_rc.right - 8.0f, row_rc.bottom - 6.0f};
          brush->SetColor(theme_.surface_hover);
          dc->FillRoundedRectangle(D2D1::RoundedRect(brc, 5.0f, 5.0f), brush);
          brush->SetColor(theme_.text_secondary);
          dc->DrawText(it.badge.c_str(), static_cast<UINT32>(it.badge.size()), np_tag_fmt_.Get(), brc, brush);
          text_r = brc.left - 6.0f;
        }
        if (it.show_dot) {
          brush->SetColor(theme_.accent);
          dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(text_r - 5.0f, (row_rc.top + row_rc.bottom) * 0.5f), 3.5f, 3.5f), brush);
          text_r -= 14.0f;
        }
        D2D1_COLOR_F fg = it.is_danger ? theme_.danger : (it.checked ? theme_.accent : theme_.text_primary);
        if (it.disabled) fg.a *= 0.38f;
        brush->SetColor(fg);
        dc->DrawText(it.label.c_str(), static_cast<UINT32>(it.label.size()), menu_fmt_.Get(),
                     D2D1::RectF(text_l, row_rc.top, std::max(text_l + 10.0f, text_r), row_rc.bottom), brush);
      }
    }
    y += ih;
  }
  if (popup_menu_.max_scroll > 1.0f) {
    float view_h = pr.bottom - pr.top;
    float total_h = view_h + popup_menu_.max_scroll;
    float thumb_h = std::max(24.0f, view_h * (view_h / total_h));
    float thumb_y = pr.top + 4.0f + (popup_menu_.scroll_y / popup_menu_.max_scroll) * (view_h - 8.0f - thumb_h);
    brush->SetColor(theme_.border);
    dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(pr.right - 5.0f, thumb_y, pr.right - 2.0f, thumb_y + thumb_h), 1.5f, 1.5f), brush);
  }
  dc->PopAxisAlignedClip();
}

}  // namespace muziko
