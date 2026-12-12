#include "ui/dock_bar.hpp"
#include "core/muziko_bridge.hpp"

#include <wrl/client.h>

#include <algorithm>
#include <cstdio>

namespace muziko {

namespace {

bool pt_in(D2D1_RECT_F r, float x, float y) {
  return x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
}

DockHitAction tab_hit_action(MainTab t) {
  switch (t) {
    case MainTab::Library: return DockHitAction::TabLibrary;
    case MainTab::Podcast: return DockHitAction::TabPodcast;
    case MainTab::Radio: return DockHitAction::TabRadio;
    case MainTab::Mine: return DockHitAction::TabMine;
    default: return DockHitAction::TabDiscover;
  }
}

const wchar_t* tab_label(MainTab t) {
  switch (t) {
    case MainTab::Library: return L"曲库";
    case MainTab::Podcast: return L"播客";
    case MainTab::Radio: return L"电台";
    case MainTab::Mine: return L"我的";
    default: return L"发现";
  }
}

}  // namespace

DockHitResult DockBar::hit_test(float x, float y) const {
  if (!pt_in(bounds_, x, y)) return {};

  const float w = bounds_.right - bounds_.left;
  const bool is_narrow = w < 720.0f;
  const bool is_compact = w >= 720.0f && w < 1024.0f;

  if (is_narrow) {
    const float top_y1 = bounds_.top + 58.0f;
    // 下排：动态导航 Tab
    if (y >= top_y1) {
      const int n = std::max(1, static_cast<int>(tab_order_.size()));
      float tab_w = (w - 20.0f) / static_cast<float>(n);
      for (int i = 0; i < n; ++i) {
        D2D1_RECT_F tr{bounds_.left + 10.0f + i * tab_w + 2.0f, top_y1 + 6.0f,
                       bounds_.left + 10.0f + (i + 1) * tab_w - 2.0f, bounds_.bottom - 8.0f};
        if (pt_in(tr, x, y)) {
          return {tab_hit_action(tab_order_[static_cast<size_t>(i)]), 0.0};
        }
      }
      return {};
    }

    // 上排右侧：队列、歌词、播放控制
    float rx = bounds_.right - 12.0f;
    D2D1_RECT_F q_rc{rx - 44.0f, bounds_.top + 12.0f, rx, top_y1 - 12.0f};
    if (pt_in(q_rc, x, y)) return {DockHitAction::ToggleQueue, 0.0};
    rx = q_rc.left - 4.0f;
    D2D1_RECT_F lrc_rc{rx - 36.0f, bounds_.top + 12.0f, rx, top_y1 - 12.0f};
    if (pt_in(lrc_rc, x, y)) return {DockHitAction::ToggleLyrics, 0.0};

    float ctrl_right = lrc_rc.left - 8.0f;
    D2D1_RECT_F next_rc{ctrl_right - 32.0f, bounds_.top + 12.0f, ctrl_right, top_y1 - 12.0f};
    D2D1_RECT_F play_rc{next_rc.left - 38.0f, bounds_.top + 10.0f, next_rc.left - 4.0f, top_y1 - 10.0f};
    D2D1_RECT_F prev_rc{play_rc.left - 36.0f, bounds_.top + 12.0f, play_rc.left - 4.0f, top_y1 - 12.0f};
    D2D1_RECT_F fav_rc{prev_rc.left - 32.0f, bounds_.top + 12.0f, prev_rc.left - 4.0f, top_y1 - 12.0f};
    if (pt_in(next_rc, x, y)) return {DockHitAction::Next, 0.0};
    if (pt_in(play_rc, x, y)) return {DockHitAction::PlayPause, 0.0};
    if (pt_in(prev_rc, x, y)) return {DockHitAction::Prev, 0.0};
    if (pt_in(fav_rc, x, y)) return {DockHitAction::ToggleFav, 0.0};

    float prog_left = bounds_.left + 14.0f + 38.0f + 8.0f;
    float prog_right = fav_rc.left - 8.0f;
    if (prog_right - prog_left > 40.0f && x >= prog_left && x <= prog_right &&
        y >= top_y1 - 20.0f && y <= top_y1) {
      double ratio = std::clamp<double>(static_cast<double>(x - prog_left) / static_cast<double>(prog_right - prog_left), 0.0, 1.0);
      return {DockHitAction::Seek, ratio};
    }
    if (x >= bounds_.left + 10.0f && x < prev_rc.left - 4.0f && y >= bounds_.top && y < top_y1) {
      return {DockHitAction::OpenNowPlaying, 0.0};
    }
    return {};
  }

  // 宽屏单条 Dock：左侧动态 Tab（每个宽 52px，起点 left + 14）
  float tx = bounds_.left + 14.0f;
  for (size_t i = 0; i < tab_order_.size(); ++i) {
    D2D1_RECT_F tr{tx, bounds_.top + 14.0f, tx + 52.0f, bounds_.bottom - 14.0f};
    if (pt_in(tr, x, y)) {
      return {tab_hit_action(tab_order_[i]), 0.0};
    }
    tx += 56.0f;
  }

  float right = bounds_.right;
  float rx = right - 14.0f;
  // 队列按钮
  {
    D2D1_RECT_F r{rx - 46.0f, bounds_.top + 16.0f, rx, bounds_.bottom - 16.0f};
    if (pt_in(r, x, y)) return {DockHitAction::ToggleQueue, 0.0};
    rx -= 50.0f;
  }
  // 宽屏内联音量滑块 + 静音开关
  if (!is_compact) {
    if (w >= 1120.0f) {
      D2D1_RECT_F vr{rx - 64.0f, bounds_.top + 20.0f, rx, bounds_.bottom - 20.0f};
      if (pt_in(vr, x, y)) {
        double ratio = std::clamp<double>(static_cast<double>(x - vr.left) / static_cast<double>(vr.right - vr.left), 0.0, 1.0);
        return {DockHitAction::SetVolume, ratio};
      }
      rx -= 68.0f;
    }
    D2D1_RECT_F mr{rx - 40.0f, bounds_.top + 16.0f, rx, bounds_.bottom - 16.0f};
    if (pt_in(mr, x, y)) return {DockHitAction::ToggleMute, 0.0};
    rx -= 44.0f;
  }
  struct BtnDef { DockHitAction act; float w; bool show_compact; };
  const BtnDef rbtns[] = {
      {DockHitAction::CycleSleep, 46.0f, false},
      {DockHitAction::CycleSpeed, 46.0f, false},
      {DockHitAction::CycleQuality, 46.0f, false},
      {DockHitAction::CycleMode, 52.0f, true},
      {DockHitAction::ToggleLyrics, 38.0f, true},
  };
  for (const auto& b : rbtns) {
    if (is_compact && !b.show_compact) continue;
    D2D1_RECT_F r{rx - b.w, bounds_.top + 16.0f, rx, bounds_.bottom - 16.0f};
    if (pt_in(r, x, y)) return {b.act, 0.0};
    rx -= (b.w + 4.0f);
  }

  // 播放控制区（上一首、播放/暂停、下一首）
  float ctrl_right = rx - 10.0f;
  D2D1_RECT_F next_rc{ctrl_right - 34.0f, bounds_.top + 16.0f, ctrl_right, bounds_.bottom - 16.0f};
  D2D1_RECT_F play_rc{next_rc.left - 42.0f, bounds_.top + 13.0f, next_rc.left - 4.0f, bounds_.bottom - 13.0f};
  D2D1_RECT_F prev_rc{play_rc.left - 38.0f, bounds_.top + 16.0f, play_rc.left - 4.0f, bounds_.bottom - 16.0f};
  D2D1_RECT_F fav_rc{prev_rc.left - 34.0f, bounds_.top + 16.0f, prev_rc.left - 4.0f, bounds_.bottom - 16.0f};
  if (pt_in(next_rc, x, y)) return {DockHitAction::Next, 0.0};
  if (pt_in(play_rc, x, y)) return {DockHitAction::PlayPause, 0.0};
  if (pt_in(prev_rc, x, y)) return {DockHitAction::Prev, 0.0};
  if (pt_in(fav_rc, x, y)) return {DockHitAction::ToggleFav, 0.0};

  // 中间进度条区域（曲目信息右侧到收藏钮左侧）
  float prog_left = tx + 60.0f;
  float prog_right = fav_rc.left - 12.0f;
  if (prog_right - prog_left > 60.0f && x >= prog_left && x <= prog_right &&
      y >= bounds_.bottom - 24.0f && y <= bounds_.bottom - 4.0f) {
    double ratio = std::clamp<double>(static_cast<double>(x - prog_left) / static_cast<double>(prog_right - prog_left), 0.0, 1.0);
    return {DockHitAction::Seek, ratio};
  }
  if (x >= tx + 6.0f && x < prev_rc.left - 6.0f) {
    return {DockHitAction::OpenNowPlaying, 0.0};
  }

  return {};
}

bool DockBar::ensure_resources(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite) const {
  if (!dc || !dwrite) return false;
  if (cached_dc_ != dc || !brush_) {
    brush_.Reset();
    cached_dc_ = dc;
    if (FAILED(dc->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0), brush_.GetAddressOf())) || !brush_) {
      return false;
    }
  }
  return make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 12.5f, true, false, fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_SEMI_BOLD, 13.0f, false, true, left_fmt_);
}

void DockBar::render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
                     ImageCache& img_cache, const ThemePalette& theme,
                     MainTab active_tab, const PlaybackController& player,
                     const UserStore& personal, bool can_play_current) const {
  if (!ensure_resources(dc, dwrite)) return;

  const float w = bounds_.right - bounds_.left;
  const bool is_narrow = w < 720.0f;
  const bool is_compact = w >= 720.0f && w < 1024.0f;

  auto* brush = brush_.Get();
  auto* fmt = fmt_.Get();
  auto* left_fmt = left_fmt_.Get();

  brush->SetColor(theme.surface);
  dc->FillRectangle(bounds_, brush);

  // 顶部分割线
  brush->SetColor(theme.border);
  dc->DrawLine(D2D1::Point2F(bounds_.left, bounds_.top),
               D2D1::Point2F(bounds_.right, bounds_.top), brush, 1.0f);

  const TrackItem* cur = player.current_track();

  auto draw_cover_and_progress = [&](float info_left, float top_y, float bot_y,
                                     float cov_size, float text_right) {
    D2D1_RECT_F cov_rc{info_left, top_y + 8.0f, info_left + cov_size, top_y + 8.0f + cov_size};
    if (cur) {
      std::string pic_key = !player.active_cover().empty()
                                ? player.active_cover()
                                : (!cur->pic.empty() ? cur->pic : ((cur->kind == "library" && cur->has_cover) ? cur->rid : std::string()));
      ID2D1Bitmap* bmp = img_cache.get_or_request(pic_key, cur->kind == "library");
      if (bmp) {
        dc->DrawBitmap(bmp, cov_rc);
      } else {
        draw_cover_placeholder(dc, brush, cov_rc, 6.0f, cur->kind, theme);
      }
    } else {
      draw_cover_placeholder(dc, brush, cov_rc, 6.0f, "", theme);
    }

    float text_left = cov_rc.right + (is_narrow ? 8.0f : 10.0f);
    const bool is_live = (cur && cur->kind == "radio");
    if (text_right > text_left + 40.0f) {
      std::wstring title = cur ? utf8_to_wide(cur->title) : L"Muziko · 众乐乐";
      brush->SetColor(theme.text_primary);
      float time_reserve = is_live ? 0.0f : (is_narrow ? 76.0f : 90.0f);
      dc->DrawText(title.c_str(), static_cast<UINT32>(title.size()), left_fmt,
                   D2D1::RectF(text_left, top_y + 8.0f, std::max(text_left + 20.0f, text_right - time_reserve), top_y + 28.0f),
                   brush);

      if (is_live) {
        std::wstring live_txt = L"LIVE 实时直播";
        brush->SetColor(theme.accent);
        dc->DrawText(live_txt.c_str(), static_cast<UINT32>(live_txt.size()), left_fmt,
                     D2D1::RectF(text_left, bot_y - 22.0f, text_right, bot_y - 4.0f), brush);
      } else {
        std::wstring time_txt = utf8_to_wide(format_time(player.position()) + " / " +
                                             format_time(player.duration()));
        brush->SetColor(theme.text_secondary);
        left_fmt->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_TRAILING);
        dc->DrawText(time_txt.c_str(), static_cast<UINT32>(time_txt.size()), left_fmt,
                     D2D1::RectF(text_right - time_reserve - 2.0f, top_y + 10.0f, text_right, top_y + 28.0f),
                     brush);
        left_fmt->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);

        float bar_y = bot_y - 12.0f;
        D2D1_RECT_F track_rc{text_left, bar_y - 2.0f, text_right, bar_y + 2.0f};
        brush->SetColor(theme.border);
        dc->FillRoundedRectangle(D2D1::RoundedRect(track_rc, 2.0f, 2.0f), brush);

        double ratio = (player.duration() > 0.1)
                           ? std::clamp(player.position() / player.duration(), 0.0, 1.0)
                           : 0.0;
        if (ratio > 0.0) {
          D2D1_RECT_F fill_rc{text_left, bar_y - 2.0f,
                              text_left + static_cast<float>((text_right - text_left) * ratio),
                              bar_y + 2.0f};
          brush->SetColor(theme.accent);
          dc->FillRoundedRectangle(D2D1::RoundedRect(fill_rc, 2.0f, 2.0f), brush);
        }
      }
    }
  };

  if (is_narrow) {
    const float top_y1 = bounds_.top + 58.0f;
    // 分隔线
    brush->SetColor(theme.border);
    dc->DrawLine(D2D1::Point2F(bounds_.left + 12.0f, top_y1),
                 D2D1::Point2F(bounds_.right - 12.0f, top_y1), brush, 0.75f);

    float rx = bounds_.right - 12.0f;
    auto draw_narrow_pill = [&](const std::wstring& txt, float pw) {
      D2D1_RECT_F r{rx - pw, bounds_.top + 12.0f, rx, top_y1 - 12.0f};
      brush->SetColor(theme.text_secondary);
      dc->DrawText(txt.c_str(), static_cast<UINT32>(txt.size()), fmt, r, brush);
      rx -= (pw + 4.0f);
    };
    if (personal.queue.empty()) draw_narrow_pill(L"队列", 44.0f);
    else draw_narrow_pill(L"队列" + std::to_wstring(personal.queue.size()), 44.0f);
    draw_narrow_pill(L"词", 36.0f);

    float ctrl_right = rx - 4.0f;
    D2D1_RECT_F next_rc{ctrl_right - 32.0f, bounds_.top + 12.0f, ctrl_right, top_y1 - 12.0f};
    D2D1_RECT_F play_rc{next_rc.left - 38.0f, bounds_.top + 10.0f, next_rc.left - 4.0f, top_y1 - 10.0f};
    D2D1_RECT_F prev_rc{play_rc.left - 36.0f, bounds_.top + 12.0f, play_rc.left - 4.0f, top_y1 - 12.0f};
    D2D1_RECT_F fav_rc{prev_rc.left - 32.0f, bounds_.top + 12.0f, prev_rc.left - 4.0f, top_y1 - 12.0f};

    bool cur_fav = cur && (cur->kind == "radio" ? personal.is_radio_subscribed(cur->canonical_key(), cur->url) : personal.is_favorite(cur->canonical_key()));
    D2D1_COLOR_F fav_c = cur_fav ? theme.accent : theme.text_secondary;
    if (!cur) fav_c.a *= 0.38f;
    brush->SetColor(fav_c);
    dc->DrawText(cur_fav ? L"♥" : L"♡", 1, fmt, fav_rc, brush);

    D2D1_COLOR_F nav_c = theme.text_primary;
    if (personal.queue.empty()) nav_c.a *= 0.38f;
    brush->SetColor(nav_c);
    dc->DrawText(L"⏮", 1, fmt, prev_rc, brush);
    dc->DrawText(L"⏭", 1, fmt, next_rc, brush);
    bool can_play = (cur != nullptr) || can_play_current;
    D2D1_COLOR_F play_bg = theme.accent;
    if (!can_play) play_bg.a *= 0.38f;
    brush->SetColor(play_bg);
    dc->FillRoundedRectangle(D2D1::RoundedRect(play_rc, 17.0f, 17.0f), brush);
    brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, can_play ? 1.0f : 0.55f));
    dc->DrawText((player.is_playing() || player.is_buffering()) ? L"⏸" : L"▶", 1, fmt, play_rc, brush);

    draw_cover_and_progress(bounds_.left + 14.0f, bounds_.top, top_y1, 38.0f, fav_rc.left - 10.0f);

    // 下排均匀分布动态 Tab
    const int n = std::max(1, static_cast<int>(tab_order_.size()));
    float tab_w = (w - 20.0f) / static_cast<float>(n);
    for (int i = 0; i < n; ++i) {
      MainTab t = tab_order_[static_cast<size_t>(i)];
      bool active = (active_tab == t);
      D2D1_RECT_F tr{bounds_.left + 10.0f + i * tab_w + 2.0f, top_y1 + 6.0f,
                     bounds_.left + 10.0f + (i + 1) * tab_w - 2.0f, bounds_.bottom - 8.0f};
      if (active) {
        brush->SetColor(theme.accent_soft);
        dc->FillRoundedRectangle(D2D1::RoundedRect(tr, 8.0f, 8.0f), brush);
      }
      brush->SetColor(active ? theme.accent : theme.text_secondary);
      const wchar_t* lbl = tab_label(t);
      dc->DrawText(lbl, static_cast<UINT32>(wcslen(lbl)), fmt, tr, brush);
    }
    return;
  }

  // 左侧动态 Tab
  float tx = bounds_.left + 14.0f;
  for (size_t i = 0; i < tab_order_.size(); ++i) {
    MainTab t = tab_order_[i];
    bool active = (active_tab == t);
    D2D1_RECT_F tr{tx, bounds_.top + 14.0f, tx + 52.0f, bounds_.bottom - 14.0f};
    if (active) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(tr, 8.0f, 8.0f), brush);
    }
    brush->SetColor(active ? theme.accent : theme.text_secondary);
    const wchar_t* lbl = tab_label(t);
    dc->DrawText(lbl, static_cast<UINT32>(wcslen(lbl)), fmt, tr, brush);
    tx += 56.0f;
  }

  // 右侧按钮
  float rx = bounds_.right - 14.0f;
  auto draw_pill = [&](const std::wstring& txt, float pw, bool highlight = false) {
    D2D1_RECT_F r{rx - pw, bounds_.top + 16.0f, rx, bounds_.bottom - 16.0f};
    if (highlight) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(r, 7.0f, 7.0f), brush);
    }
    brush->SetColor(highlight ? theme.accent : theme.text_secondary);
    dc->DrawText(txt.c_str(), static_cast<UINT32>(txt.size()), fmt, r, brush);
    rx -= (pw + 4.0f);
  };

  if (personal.queue.empty()) {
    draw_pill(L"队列", 46.0f);
  } else {
    draw_pill(L"队列" + std::to_wstring(personal.queue.size()), 46.0f);
  }
  if (!is_compact) {
    if (w >= 1120.0f) {
      float vl = rx - 64.0f;
      float cy = (bounds_.top + bounds_.bottom) * 0.5f;
      brush->SetColor(theme.border);
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(vl, cy - 2.0f, rx, cy + 2.0f), 2.0f, 2.0f), brush);
      float vol_ratio = static_cast<float>(std::clamp(personal.volume, 0.0, 1.0));
      if (vol_ratio > 0.0f) {
        brush->SetColor(theme.accent);
        dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(vl, cy - 2.0f, vl + 64.0f * vol_ratio, cy + 2.0f), 2.0f, 2.0f), brush);
      }
      float knob_x = vl + 64.0f * vol_ratio;
      brush->SetColor(theme.accent);
      dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(knob_x, cy), 4.5f, 4.5f), brush);
      rx -= 68.0f;
    }
    draw_pill(personal.muted() ? L"静音" : L"音量", 40.0f, personal.muted());
    if (player.sleep_minutes() > 0) {
      int rem = (player.sleep_remaining_secs() + 59) / 60;
      draw_pill(std::to_wstring(rem) + L"m", 46.0f, true);
    } else {
      draw_pill(L"定时", 46.0f);
    }
    const bool is_live_ctrl = (cur && cur->kind == "radio");
    draw_pill(is_live_ctrl ? L"1.0x" : utf8_to_wide(format_speed_label(player.current_speed())),
              46.0f, !is_live_ctrl && player.current_speed() > 1.01);
    draw_pill(utf8_to_wide(quality_label(personal.quality)), 46.0f,
              personal.quality == AudioQuality::Lossless);
  }
  draw_pill(utf8_to_wide(play_mode_label(personal.play_mode)).substr(0, 2), 52.0f);
  draw_pill(L"词", 38.0f);

  // 播放控制按钮
  float ctrl_right = rx - 10.0f;
  D2D1_RECT_F next_rc{ctrl_right - 34.0f, bounds_.top + 16.0f, ctrl_right, bounds_.bottom - 16.0f};
  D2D1_RECT_F play_rc{next_rc.left - 42.0f, bounds_.top + 13.0f, next_rc.left - 4.0f, bounds_.bottom - 13.0f};
  D2D1_RECT_F prev_rc{play_rc.left - 38.0f, bounds_.top + 16.0f, play_rc.left - 4.0f, bounds_.bottom - 16.0f};
  D2D1_RECT_F fav_rc{prev_rc.left - 34.0f, bounds_.top + 16.0f, prev_rc.left - 4.0f, bounds_.bottom - 16.0f};

  bool cur_fav = cur && (cur->kind == "radio" ? personal.is_radio_subscribed(cur->canonical_key(), cur->url) : personal.is_favorite(cur->canonical_key()));
  D2D1_COLOR_F fav_c = cur_fav ? theme.accent : theme.text_secondary;
  if (!cur) fav_c.a *= 0.38f;
  brush->SetColor(fav_c);
  dc->DrawText(cur_fav ? L"♥" : L"♡", 1, fmt, fav_rc, brush);

  D2D1_COLOR_F nav_c = theme.text_primary;
  if (personal.queue.empty()) nav_c.a *= 0.38f;
  brush->SetColor(nav_c);
  dc->DrawText(L"⏮", 1, fmt, prev_rc, brush);
  dc->DrawText(L"⏭", 1, fmt, next_rc, brush);

  bool can_play = (cur != nullptr) || can_play_current;
  D2D1_COLOR_F play_bg = theme.accent;
  if (!can_play) play_bg.a *= 0.38f;
  brush->SetColor(play_bg);
  dc->FillRoundedRectangle(D2D1::RoundedRect(play_rc, 19.0f, 19.0f), brush);
  brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, can_play ? 1.0f : 0.55f));
  const wchar_t* p_txt = (player.is_playing() || player.is_buffering()) ? L"⏸" : L"▶";
  dc->DrawText(p_txt, 1, fmt, play_rc, brush);

  // 封面 + 曲目信息 + 进度条
  draw_cover_and_progress(tx + 10.0f, bounds_.top + 4.0f, bounds_.bottom - 3.0f, 44.0f, fav_rc.left - 12.0f);
}

}  // namespace muziko
