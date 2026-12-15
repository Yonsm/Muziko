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
    case MainTab::Library: return tr(L"曲库", L"Library");
    case MainTab::Podcast: return tr(L"播客", L"Podcast");
    case MainTab::Radio: return tr(L"电台", L"Radio");
    case MainTab::Mine: return tr(L"我的", L"Mine");
    default: return tr(L"发现", L"Discover");
  }
}

IconKind tab_icon(MainTab t) {
  switch (t) {
    case MainTab::Library: return IconKind::Music;
    case MainTab::Podcast: return IconKind::Podcast;
    case MainTab::Radio: return IconKind::Radio;
    case MainTab::Mine: return IconKind::Heart;
    default: return IconKind::Globe;
  }
}

// 4→10 通用优先级预算：1=歌词 2=上一首 3=循环 4=倍速 5=定时 6=音量
int dock_opt_level(float player_w) {
  constexpr float kCosts[] = {38.0f, 38.0f, 38.0f, 48.0f, 42.0f, 100.0f};
  float left = player_w - 385.0f;
  int n = 0;
  for (float c : kCosts) {
    if (left < c) break;
    left -= c;
    ++n;
  }
  return n;
}

struct DockLayout {
  bool is_narrow = false;
  int opt = 0;
  float tx = 0.0f, row_top = 0.0f, row_bot = 0.0f, pw = 38.0f;
  D2D1_RECT_F queue_rc{}, vol_rc{}, mute_rc{}, sleep_rc{}, speed_rc{}, mode_rc{}, lrc_rc{};
  D2D1_RECT_F next_rc{}, play_rc{}, prev_rc{}, fav_rc{};
  float prog_left = 0.0f, prog_right = 0.0f;
};

DockLayout compute_dock_layout(D2D1_RECT_F b, size_t tab_count) {
  DockLayout L{};
  const float w = b.right - b.left;
  L.is_narrow = w < 720.0f;
  L.row_top = b.top;
  L.row_bot = L.is_narrow ? (b.top + 58.0f) : b.bottom;
  const float pad_y = L.is_narrow ? 12.0f : 16.0f;
  L.tx = b.left + 14.0f + (L.is_narrow ? 0.0f : static_cast<float>(tab_count) * 56.0f);
  const float player_w = L.is_narrow ? (w - 24.0f) : (b.right - 14.0f - L.tx - 10.0f);
  L.opt = dock_opt_level(player_w);

  float rx = b.right - (L.is_narrow ? 12.0f : 14.0f);
  auto take = [&](float rw) {
    D2D1_RECT_F r{rx - rw, L.row_top + pad_y, rx, L.row_bot - pad_y};
    rx -= (rw + 4.0f);
    return r;
  };
  const float bw = L.is_narrow ? 32.0f : 34.0f;
  L.queue_rc = take(bw);
  if (L.opt >= 6) {
    L.vol_rc = {rx - 64.0f, L.row_top + 20.0f, rx, L.row_bot - 20.0f};
    rx -= 68.0f;
    L.mute_rc = take(28.0f);
  }
  if (L.opt >= 5) L.sleep_rc = take(38.0f);
  if (L.opt >= 4) L.speed_rc = take(44.0f);
  if (L.opt >= 3) L.mode_rc = take(bw);
  if (L.opt >= 1) L.lrc_rc = take(bw);

  rx -= (L.is_narrow ? 4.0f : 10.0f);
  L.pw = L.is_narrow ? 34.0f : 38.0f;
  L.next_rc = take(bw);
  const float play_pad = L.is_narrow ? 10.0f : 13.0f;
  L.play_rc = {rx - L.pw, L.row_top + play_pad, rx, L.row_bot - play_pad};
  rx -= (L.pw + 4.0f);
  if (L.opt >= 2) L.prev_rc = take(bw);
  L.fav_rc = take(bw);
  L.prog_left = L.is_narrow ? (b.left + 60.0f) : (L.tx + 60.0f);
  L.prog_right = L.fav_rc.left - (L.is_narrow ? 8.0f : 12.0f);
  return L;
}

D2D1_RECT_F tab_rect(D2D1_RECT_F b, const DockLayout& L, size_t i, size_t n) {
  if (L.is_narrow) {
    float tab_w = (b.right - b.left - 20.0f) / static_cast<float>(std::max<size_t>(1, n));
    return {b.left + 10.0f + static_cast<float>(i) * tab_w + 2.0f, L.row_bot + 4.0f,
            b.left + 10.0f + static_cast<float>(i + 1) * tab_w - 2.0f, b.bottom - 4.0f};
  }
  float tx = b.left + 14.0f + static_cast<float>(i) * 56.0f;
  return {tx, b.top + 8.0f, tx + 52.0f, b.bottom - 8.0f};
}

}  // namespace

DockHitResult DockBar::hit_test(float x, float y) const {
  if (!pt_in(bounds_, x, y)) return {};

  const DockLayout L = compute_dock_layout(bounds_, tab_order_.size());
  if (!L.is_narrow || y >= L.row_bot) {
    for (size_t i = 0; i < tab_order_.size(); ++i) {
      if (pt_in(tab_rect(bounds_, L, i, tab_order_.size()), x, y))
        return {tab_hit_action(tab_order_[i]), 0.0};
    }
    if (L.is_narrow) return {};
  }

  if (pt_in(L.queue_rc, x, y)) return {DockHitAction::ToggleQueue, 0.0};
  if (L.opt >= 6) {
    if (pt_in(L.vol_rc, x, y)) {
      double ratio = std::clamp<double>(static_cast<double>(x - L.vol_rc.left) / static_cast<double>(L.vol_rc.right - L.vol_rc.left), 0.0, 1.0);
      return {DockHitAction::SetVolume, ratio};
    }
    if (pt_in(L.mute_rc, x, y)) return {DockHitAction::ToggleMute, 0.0};
  }
  if (L.opt >= 5 && pt_in(L.sleep_rc, x, y)) return {DockHitAction::CycleSleep, 0.0};
  if (L.opt >= 4 && pt_in(L.speed_rc, x, y)) return {DockHitAction::CycleSpeed, 0.0};
  if (L.opt >= 3 && pt_in(L.mode_rc, x, y)) return {DockHitAction::CycleMode, 0.0};
  if (L.opt >= 1 && pt_in(L.lrc_rc, x, y)) return {DockHitAction::ToggleLyrics, 0.0};
  if (pt_in(L.next_rc, x, y)) return {DockHitAction::Next, 0.0};
  if (pt_in(L.play_rc, x, y)) return {DockHitAction::PlayPause, 0.0};
  if (L.opt >= 2 && pt_in(L.prev_rc, x, y)) return {DockHitAction::Prev, 0.0};
  if (pt_in(L.fav_rc, x, y)) return {DockHitAction::ToggleFav, 0.0};

  if (L.prog_right - L.prog_left > 40.0f && x >= L.prog_left && x <= L.prog_right &&
      y >= L.row_bot - 22.0f && y <= L.row_bot) {
    double ratio = std::clamp<double>(static_cast<double>(x - L.prog_left) / static_cast<double>(L.prog_right - L.prog_left), 0.0, 1.0);
    return {DockHitAction::Seek, ratio};
  }
  if (x >= (L.is_narrow ? bounds_.left + 10.0f : L.tx + 6.0f) && x < L.fav_rc.left - 4.0f && y >= L.row_top && y < L.row_bot) {
    return {DockHitAction::OpenNowPlaying, 0.0};
  }

  return {};
}

double DockBar::seek_ratio_for_x(float x) const {
  const DockLayout L = compute_dock_layout(bounds_, tab_order_.size());
  float w = L.prog_right - L.prog_left;
  if (w <= 1.0f) return 0.0;
  return std::clamp<double>(static_cast<double>(x - L.prog_left) / static_cast<double>(w), 0.0, 1.0);
}

double DockBar::volume_ratio_for_x(float x) const {
  const DockLayout L = compute_dock_layout(bounds_, tab_order_.size());
  float w = L.vol_rc.right - L.vol_rc.left;
  if (w <= 1.0f) return 0.0;
  return std::clamp<double>(static_cast<double>(x - L.vol_rc.left) / static_cast<double>(w), 0.0, 1.0);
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
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 10.5f, true, false, tab_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_SEMI_BOLD, 13.0f, false, true, left_fmt_);
}

void DockBar::render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
                     ImageCache& img_cache, const ThemePalette& theme,
                     MainTab active_tab, const PlaybackController& player,
                     const UserStore& personal) const {
  if (!ensure_resources(dc, dwrite)) return;

  const DockLayout L = compute_dock_layout(bounds_, tab_order_.size());

  auto* brush = brush_.Get();
  auto* fmt = fmt_.Get();
  auto* left_fmt = left_fmt_.Get();

  // 悬浮圆角卡片（0.92 透明度 + 柔和阴影 + 1px 边框）
  D2D1_RECT_F shadow_rc{bounds_.left, bounds_.top + 4.0f, bounds_.right, bounds_.bottom + 4.0f};
  brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, theme.is_dark ? 0.28f : 0.10f));
  dc->FillRoundedRectangle(D2D1::RoundedRect(shadow_rc, 22.0f, 22.0f), brush);

  D2D1_COLOR_F glass_bg = theme.surface;
  glass_bg.a = 0.92f;
  brush->SetColor(glass_bg);
  dc->FillRoundedRectangle(D2D1::RoundedRect(bounds_, 22.0f, 22.0f), brush);

  brush->SetColor(theme.border);
  dc->DrawRoundedRectangle(D2D1::RoundedRect(bounds_, 22.0f, 22.0f), brush, 1.0f);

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
        draw_cover_placeholder(dc, brush, icons_, cov_rc, 6.0f, cur->kind, theme);
      }
    } else {
      draw_cover_placeholder(dc, brush, icons_, cov_rc, 6.0f, "", theme);
    }

    float text_left = cov_rc.right + (L.is_narrow ? 8.0f : 10.0f);
    const bool is_live = (cur && cur->kind == "radio");
    if (text_right > text_left + 40.0f) {
      std::wstring title = cur ? utf8_to_wide(cur->title) : tr(L"Muziko · 众乐乐", L"Muziko");
      brush->SetColor(theme.text_primary);
      float time_reserve = is_live ? 0.0f : (L.is_narrow ? 76.0f : 90.0f);
      dc->DrawText(title.c_str(), static_cast<UINT32>(title.size()), left_fmt,
                   D2D1::RectF(text_left, top_y + 8.0f, std::max(text_left + 20.0f, text_right - time_reserve), top_y + 28.0f),
                   brush);

      if (is_live) {
        std::wstring live_txt = player.is_proxied() ? tr(L"LIVE 实时直播 · 代理", L"LIVE · Proxy") : tr(L"LIVE 实时直播", L"LIVE");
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

  auto draw_tab = [&](D2D1_RECT_F tr, MainTab t) {
    bool active = (active_tab == t);
    if (active) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(tr, 10.0f, 10.0f), brush);
    }
    brush->SetColor(active ? theme.accent : theme.text_secondary);
    D2D1_RECT_F ico_rc{tr.left, tr.top + (L.is_narrow ? 3.0f : 5.0f), tr.right, tr.top + (L.is_narrow ? 21.0f : 27.0f)};
    icons_.draw(dc, brush, ico_rc, tab_icon(t), L.is_narrow ? 15.0f : 18.0f, active ? 2.05f : 1.85f);
    D2D1_RECT_F lbl_rc{tr.left, tr.bottom - (L.is_narrow ? 17.0f : 20.0f), tr.right, tr.bottom - 2.0f};
    const wchar_t* lbl = tab_label(t);
    dc->DrawText(lbl, static_cast<UINT32>(wcslen(lbl)), tab_fmt_.Get(), lbl_rc, brush);
  };

  if (L.is_narrow) {
    brush->SetColor(theme.border);
    dc->DrawLine(D2D1::Point2F(bounds_.left + 12.0f, L.row_bot),
                 D2D1::Point2F(bounds_.right - 12.0f, L.row_bot), brush, 0.75f);
  }
  for (size_t i = 0; i < tab_order_.size(); ++i) {
    draw_tab(tab_rect(bounds_, L, i, tab_order_.size()), tab_order_[i]);
  }

  auto draw_pill = [&](D2D1_RECT_F r, const std::wstring& txt, bool highlight = false) {
    if (highlight) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(r, 7.0f, 7.0f), brush);
    }
    brush->SetColor(highlight ? theme.accent : theme.text_secondary);
    dc->DrawText(txt.c_str(), static_cast<UINT32>(txt.size()), fmt, r, brush);
  };
  auto draw_btn_icon = [&](D2D1_RECT_F r, IconKind k, bool highlight = false, float sz = 18.0f) {
    if (highlight) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(r, 7.0f, 7.0f), brush);
    }
    brush->SetColor(highlight ? theme.accent : theme.text_secondary);
    icons_.draw(dc, brush, r, k, sz, highlight ? 2.05f : 1.85f);
  };

  draw_btn_icon(L.queue_rc, IconKind::Queue);
  if (L.opt >= 6) {
    float cy = (L.row_top + L.row_bot) * 0.5f;
    brush->SetColor(theme.border);
    dc->FillRoundedRectangle(D2D1::RoundedRect({L.vol_rc.left, cy - 2.0f, L.vol_rc.right, cy + 2.0f}, 2.0f, 2.0f), brush);
    float vol_ratio = static_cast<float>(std::clamp(personal.volume, 0.0, 1.0));
    if (vol_ratio > 0.0f) {
      brush->SetColor(theme.accent);
      dc->FillRoundedRectangle(D2D1::RoundedRect({L.vol_rc.left, cy - 2.0f, L.vol_rc.left + 64.0f * vol_ratio, cy + 2.0f}, 2.0f, 2.0f), brush);
    }
    brush->SetColor(theme.accent);
    dc->FillEllipse(D2D1::Ellipse({L.vol_rc.left + 64.0f * vol_ratio, cy}, 4.5f, 4.5f), brush);
    draw_btn_icon(L.mute_rc, personal.muted() ? IconKind::VolMute : IconKind::Vol, personal.muted(), 16.0f);
  }
  if (L.opt >= 5) {
    if (player.sleep_minutes() > 0) draw_pill(L.sleep_rc, std::to_wstring((player.sleep_remaining_secs() + 59) / 60) + L"m", true);
    else draw_btn_icon(L.sleep_rc, IconKind::Sleep);
  }
  if (L.opt >= 4) {
    const bool is_live_ctrl = (cur && cur->kind == "radio");
    draw_pill(L.speed_rc, is_live_ctrl ? L"1.0x" : utf8_to_wide(format_speed_label(player.current_speed())),
              !is_live_ctrl && player.current_speed() > 1.01);
  }
  if (L.opt >= 3) {
    IconKind mk = IconKind::Repeat;
    if (personal.play_mode == PlayMode::Single) mk = IconKind::Repeat1;
    else if (personal.play_mode == PlayMode::Shuffle) mk = IconKind::Shuffle;
    else if (personal.play_mode == PlayMode::Order) mk = IconKind::Order;
    draw_btn_icon(L.mode_rc, mk, personal.play_mode != PlayMode::List);
  }
  if (L.opt >= 1) draw_btn_icon(L.lrc_rc, IconKind::Lyric);

  bool cur_fav = cur && (cur->kind == "radio"
                             ? personal.is_radio_subscribed(cur->canonical_key(), cur->url)
                             : personal.is_favorite(cur->canonical_key()));
  D2D1_COLOR_F fav_c = cur_fav ? theme.accent : theme.text_secondary;
  if (!cur) fav_c.a *= 0.38f;
  brush->SetColor(fav_c);
  icons_.draw(dc, brush, L.fav_rc, cur_fav ? IconKind::HeartFill : IconKind::Heart, 18.0f);

  D2D1_COLOR_F nav_c = theme.text_primary;
  if (personal.queue.empty()) nav_c.a *= 0.38f;
  brush->SetColor(nav_c);
  if (L.opt >= 2) icons_.draw(dc, brush, L.prev_rc, IconKind::Prev, 18.0f);
  icons_.draw(dc, brush, L.next_rc, IconKind::Next, 18.0f);

  if (player.is_buffering()) {
    float t = static_cast<float>(GetTickCount64() % 1200ULL) / 1200.0f;
    float cx = (L.play_rc.left + L.play_rc.right) * 0.5f;
    float cy = (L.play_rc.top + L.play_rc.bottom) * 0.5f;
    float r = L.pw * 0.5f + t * 8.0f;
    D2D1_COLOR_F ring = theme.accent;
    ring.a = 0.58f * (1.0f - t);
    brush->SetColor(ring);
    dc->DrawEllipse(D2D1::Ellipse(D2D1::Point2F(cx, cy), r, r), brush, 2.0f);
  }
  brush->SetColor(theme.accent);
  dc->FillRoundedRectangle(D2D1::RoundedRect(L.play_rc, L.pw * 0.5f, L.pw * 0.5f), brush);
  brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f));
  icons_.draw(dc, brush, L.play_rc, (player.is_playing() || player.is_buffering()) ? IconKind::Pause : IconKind::Play, L.is_narrow ? 18.0f : 20.0f);

  if (L.is_narrow) {
    draw_cover_and_progress(bounds_.left + 14.0f, bounds_.top, L.row_bot, 38.0f, L.fav_rc.left - 10.0f);
  } else {
    draw_cover_and_progress(L.tx + 10.0f, bounds_.top + 4.0f, bounds_.bottom - 3.0f, 44.0f, L.fav_rc.left - 12.0f);
  }
}

}  // namespace muziko
