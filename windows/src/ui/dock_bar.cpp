#include "ui/dock_bar.hpp"
#include "core/muziko_bridge.hpp"

#include <wrl/client.h>

#include <algorithm>
#include <cmath>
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

// 按可用宽度预算决定可选控件可见性（剩余空间 = player_w - 410，按优先级依次分配）
DockOverflow compute_dock_overflow(float player_w) {
  DockOverflow ov{};
  float left = player_w - 410.0f;
  bool shown[6] = {false, false, false, false, false, false};
  constexpr float kCosts[6] = {36.0f, 36.0f, 44.0f, 36.0f, 32.0f, 74.0f};
  for (int i = 0; i < 6; ++i) {
    if (left < kCosts[i]) break;
    left -= kCosts[i];
    shown[i] = true;
  }
  ov.fav_hidden = !shown[0];
  ov.loop_hidden = !shown[1];
  ov.speed_hidden = !shown[2];
  ov.sleep_hidden = !shown[3];
  ov.vol_mute_hidden = !shown[4];
  ov.vol_slider_hidden = !shown[5];
  return ov;
}

struct DockLayout {
  bool is_narrow = false;
  bool compact = false;
  bool compact_wide = false;
  DockOverflow ov{};
  float tab_w = 66.0f, tab_gap = 4.0f;
  float tx = 0.0f, row_top = 0.0f, row_bot = 0.0f, tab_card_top = 0.0f, pw = 38.0f;
  float prog_top = 0.0f, prog_bot = 0.0f, time_left = 0.0f, time_right = 0.0f;
  float ctrl_top = 0.0f, ctrl_bot = 0.0f, info_left = 0.0f, info_right = 0.0f;
  D2D1_RECT_F queue_rc{}, vol_rc{}, mute_rc{}, sleep_rc{}, speed_rc{}, mode_rc{}, lrc_rc{};
  D2D1_RECT_F next_rc{}, play_rc{}, prev_rc{}, fav_rc{};
  float prog_left = 0.0f, prog_right = 0.0f;
};

DockLayout compute_dock_layout(D2D1_RECT_F b, size_t tab_count) {
  DockLayout L{};
  const float w = b.right - b.left;
  L.is_narrow = w < DockBar::kNarrowBreakW;
  L.compact = w <= DockBar::kCompactDockMaxW;
  L.compact_wide = !L.is_narrow && w < DockBar::kCompactWideBreakW;
  L.tab_w = L.compact_wide ? 52.0f : 66.0f;
  L.tab_gap = 4.0f;
  L.row_top = b.top;
  L.row_bot = L.is_narrow ? (b.top + 82.0f) : b.bottom;
  L.tab_card_top = L.row_bot + 10.0f;
  float tabs_total_w = static_cast<float>(tab_count) * L.tab_w +
                       static_cast<float>(tab_count > 0 ? tab_count - 1 : 0) * L.tab_gap;
  const float pad_x = L.compact_wide ? 12.0f : 16.0f;
  const float sep_pad = L.compact_wide ? 10.0f : 16.0f;
  L.tx = b.left + pad_x + (L.is_narrow ? 0.0f : tabs_total_w + sep_pad + 0.5f);

  const float player_left = L.is_narrow ? (b.left + 14.0f) : (b.left + pad_x + tabs_total_w + sep_pad * 2.0f + 1.0f);
  const float player_right = b.right - (L.is_narrow ? 14.0f : pad_x);
  const float player_w = std::max(0.0f, player_right - player_left);
  L.ov = compute_dock_overflow(player_w);

  // Row 1: DockProgressRow (full player width)
  L.prog_top = b.top + 8.0f;
  L.prog_bot = b.top + (L.is_narrow ? 24.0f : 26.0f);
  L.time_left = player_left;
  L.time_right = player_right;
  L.prog_left = player_left + 42.0f + 8.0f;
  L.prog_right = player_right - 42.0f - 8.0f;

  // Row 2: Controls + Track Info
  L.ctrl_top = L.prog_bot + 4.0f;
  L.ctrl_bot = L.row_bot - (L.is_narrow ? 8.0f : 10.0f);
  const float cy = (L.ctrl_top + L.ctrl_bot) * 0.5f;
  L.info_left = player_left;

  float rx = player_right;
  const float bh = L.is_narrow ? 32.0f : 34.0f;
  const float bw = L.is_narrow ? 32.0f : 34.0f;
  auto take = [&](float rw) {
    D2D1_RECT_F r{rx - rw, cy - bh * 0.5f, rx, cy + bh * 0.5f};
    rx -= (rw + (L.is_narrow ? 2.0f : 3.0f));
    return r;
  };
  // 统一 Dock 按钮顺序：lrc? | queue | prev | play | next | fav? | loop? | speed? | sleep? | mute? | vol?
  if (!L.ov.vol_slider_hidden) {
    L.vol_rc = {rx - 64.0f, cy - 10.0f, rx, cy + 10.0f};
    rx -= 68.0f;
  }
  if (!L.ov.vol_mute_hidden) L.mute_rc = take(28.0f);
  if (!L.ov.sleep_hidden) L.sleep_rc = take(bw);
  if (!L.ov.speed_hidden) L.speed_rc = take(42.0f);
  if (!L.ov.loop_hidden) L.mode_rc = take(bw);
  if (!L.ov.fav_hidden) L.fav_rc = take(bw);
  L.next_rc = take(bw);
  L.pw = L.is_narrow ? 34.0f : 38.0f;
  L.play_rc = {rx - L.pw, cy - L.pw * 0.5f, rx, cy + L.pw * 0.5f};
  rx -= (L.pw + (L.is_narrow ? 2.0f : 3.0f));
  L.prev_rc = take(bw);
  L.queue_rc = take(bw);
  if (!L.compact) L.lrc_rc = take(bw);
  L.info_right = rx - 4.0f;
  return L;
}

D2D1_RECT_F tab_rect(D2D1_RECT_F b, const DockLayout& L, size_t i, size_t n) {
  if (L.is_narrow) {
    float tab_w = (b.right - b.left - 16.0f) / static_cast<float>(std::max<size_t>(1, n));
    return {b.left + 8.0f + static_cast<float>(i) * tab_w + 2.0f, L.tab_card_top + 6.0f,
            b.left + 8.0f + static_cast<float>(i + 1) * tab_w - 2.0f, b.bottom - 6.0f};
  }
  const float pad_x = L.compact_wide ? 12.0f : 16.0f;
  float tx = b.left + pad_x + static_cast<float>(i) * (L.tab_w + L.tab_gap);
  return {tx, b.top + 10.0f, tx + L.tab_w, b.bottom - 10.0f};
}

}  // namespace

DockOverflow DockBar::overflow() const {
  return compute_dock_layout(bounds_, tab_order_.size()).ov;
}

DockHitResult DockBar::hit_test(float x, float y) const {
  if (!pt_in(bounds_, x, y)) return {};

  const DockLayout L = compute_dock_layout(bounds_, tab_order_.size());
  if (L.is_narrow) {
    if (y >= L.tab_card_top && y <= bounds_.bottom) {
      for (size_t i = 0; i < tab_order_.size(); ++i) {
        if (pt_in(tab_rect(bounds_, L, i, tab_order_.size()), x, y))
          return {tab_hit_action(tab_order_[i]), 0.0};
      }
      return {};
    }
    if (y > L.row_bot) return {};
  } else {
    for (size_t i = 0; i < tab_order_.size(); ++i) {
      if (pt_in(tab_rect(bounds_, L, i, tab_order_.size()), x, y))
        return {tab_hit_action(tab_order_[i]), 0.0};
    }
  }

  if (L.prog_right - L.prog_left > 40.0f && x >= L.prog_left && x <= L.prog_right &&
      y >= L.prog_top - 2.0f && y <= L.prog_bot + 2.0f) {
    double ratio = std::clamp<double>(static_cast<double>(x - L.prog_left) / static_cast<double>(L.prog_right - L.prog_left), 0.0, 1.0);
    return {DockHitAction::Seek, ratio};
  }

  if (pt_in(L.queue_rc, x, y)) return {DockHitAction::ToggleQueue, 0.0};
  if (!L.ov.vol_slider_hidden && pt_in(L.vol_rc, x, y)) {
    double ratio = std::clamp<double>(static_cast<double>(x - L.vol_rc.left) / static_cast<double>(L.vol_rc.right - L.vol_rc.left), 0.0, 1.0);
    return {DockHitAction::SetVolume, ratio};
  }
  if (!L.ov.vol_mute_hidden && pt_in(L.mute_rc, x, y)) return {DockHitAction::ToggleMute, 0.0};
  if (!L.ov.sleep_hidden && pt_in(L.sleep_rc, x, y)) return {DockHitAction::CycleSleep, 0.0};
  if (!L.ov.speed_hidden && pt_in(L.speed_rc, x, y)) return {DockHitAction::CycleSpeed, 0.0};
  if (!L.ov.loop_hidden && pt_in(L.mode_rc, x, y)) return {DockHitAction::CycleMode, 0.0};
  if (!L.compact && pt_in(L.lrc_rc, x, y)) return {DockHitAction::ToggleLyrics, 0.0};
  if (pt_in(L.next_rc, x, y)) return {DockHitAction::Next, 0.0};
  if (pt_in(L.play_rc, x, y)) return {DockHitAction::PlayPause, 0.0};
  if (pt_in(L.prev_rc, x, y)) return {DockHitAction::Prev, 0.0};
  if (!L.ov.fav_hidden && pt_in(L.fav_rc, x, y)) return {DockHitAction::ToggleFav, 0.0};

  if (x >= L.info_left && x < L.info_right && y >= L.ctrl_top && y <= L.ctrl_bot) {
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
  return make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 12.0f, true, false, fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 11.5f, true, false, tab_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 14.5f, false, true, left_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_NORMAL, 12.0f, false, true, sub_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_NORMAL, 11.0f, false, true, time_fmt_);
}

void DockBar::render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
                     ImageCache& img_cache, const ThemePalette& theme,
                     MainTab active_tab, const PlaybackController& player,
                     const UserStore& personal, DockHitAction hover_action,
                     int active_overlay) const {
  if (!ensure_resources(dc, dwrite)) return;

  const DockLayout L = compute_dock_layout(bounds_, tab_order_.size());

  auto* brush = brush_.Get();
  auto* fmt = fmt_.Get();
  auto* left_fmt = left_fmt_.Get();
  auto* sub_fmt = sub_fmt_.Get();
  auto* time_fmt = time_fmt_.Get();

  // 悬浮玻璃圆角卡片：宽屏单卡合一，窄屏拆分播放卡 + 导航卡（与 Web/Apple 悬浮玻璃 Dock 一致）
  auto draw_glass_card = [&](D2D1_RECT_F card_rc) {
    D2D1_RECT_F sh_far{card_rc.left - 2.0f, card_rc.top + 6.0f, card_rc.right + 2.0f, card_rc.bottom + 9.0f};
    brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, theme.is_dark ? 0.30f : 0.09f));
    dc->FillRoundedRectangle(D2D1::RoundedRect(sh_far, 24.0f, 24.0f), brush);

    D2D1_RECT_F sh_near{card_rc.left, card_rc.top + 2.0f, card_rc.right, card_rc.bottom + 4.0f};
    brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, theme.is_dark ? 0.22f : 0.07f));
    dc->FillRoundedRectangle(D2D1::RoundedRect(sh_near, 22.0f, 22.0f), brush);

    D2D1_COLOR_F glass_bg = theme.surface;
    glass_bg.a = 0.97f;
    brush->SetColor(glass_bg);
    dc->FillRoundedRectangle(D2D1::RoundedRect(card_rc, 22.0f, 22.0f), brush);

    brush->SetColor(theme.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(card_rc, 22.0f, 22.0f), brush, 1.0f);
  };
  if (L.is_narrow) {
    draw_glass_card({bounds_.left, bounds_.top, bounds_.right, L.row_bot});
    draw_glass_card({bounds_.left, L.tab_card_top, bounds_.right, bounds_.bottom});
  } else {
    draw_glass_card(bounds_);
  }

  const TrackItem* cur = player.current_track();
  const bool is_live = (cur && cur->kind == "radio");

  // Row 1: DockProgressRow
  if (is_live) {
    std::wstring live_txt = player.is_proxied() ? tr(L"LIVE 实时直播 · 代理", L"LIVE · Proxy") : tr(L"LIVE 实时直播", L"LIVE");
    brush->SetColor(theme.accent);
    dc->DrawText(live_txt.c_str(), static_cast<UINT32>(live_txt.size()), time_fmt,
                 D2D1::RectF(L.time_left, L.prog_top, L.time_right, L.prog_bot), brush);
  } else if (L.prog_right > L.prog_left + 20.0f) {
    D2D1_COLOR_F tcol = theme.text_secondary;
    if (!cur) tcol.a *= 0.38f;
    brush->SetColor(tcol);

    std::wstring cur_t = utf8_to_wide(format_time(player.position()));
    time_fmt->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_TRAILING);
    dc->DrawText(cur_t.c_str(), static_cast<UINT32>(cur_t.size()), time_fmt,
                 D2D1::RectF(L.time_left, L.prog_top, L.time_left + 42.0f, L.prog_bot), brush);

    std::wstring dur_t = utf8_to_wide(format_time(player.duration()));
    time_fmt->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING);
    dc->DrawText(dur_t.c_str(), static_cast<UINT32>(dur_t.size()), time_fmt,
                 D2D1::RectF(L.time_right - 42.0f, L.prog_top, L.time_right, L.prog_bot), brush);

    float bar_y = (L.prog_top + L.prog_bot) * 0.5f;
    D2D1_COLOR_F track_col = theme.border;
    if (!cur) track_col.a *= 0.5f;
    brush->SetColor(track_col);
    dc->FillRoundedRectangle(D2D1::RoundedRect({L.prog_left, bar_y - 2.0f, L.prog_right, bar_y + 2.0f}, 2.0f, 2.0f), brush);

    double ratio = (cur && player.duration() > 0.1)
                       ? std::clamp(player.position() / player.duration(), 0.0, 1.0)
                       : 0.0;
    float fill_x = L.prog_left + static_cast<float>((L.prog_right - L.prog_left) * ratio);
    if (ratio > 0.0) {
      brush->SetColor(theme.accent);
      dc->FillRoundedRectangle(D2D1::RoundedRect({L.prog_left, bar_y - 2.0f, fill_x, bar_y + 2.0f}, 2.0f, 2.0f), brush);
    }
    if (cur && player.duration() > 0.1) {
      float knob_r = (hover_action == DockHitAction::Seek) ? 5.5f : 4.2f;
      brush->SetColor(theme.accent);
      dc->FillEllipse(D2D1::Ellipse({fill_x, bar_y}, knob_r, knob_r), brush);
    }
  }

  // Row 2 Left: Cover + 2-line track info（对齐 macOS ShellDockView：无粉底色、封面无方向指示符）
  {
    float info_right = L.info_right;
    const bool now_active = (active_overlay > 0);
    if (hover_action == DockHitAction::OpenNowPlaying && info_right > L.info_left + 16.0f) {
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect({L.info_left - 4.0f, L.ctrl_top, info_right, L.ctrl_bot}, 12.0f, 12.0f), brush);
    }
    float cov_sz = L.is_narrow ? 34.0f : 38.0f;
    float cov_r = L.is_narrow ? 9.0f : 10.0f;
    float cov_y = (L.ctrl_top + L.ctrl_bot - cov_sz) * 0.5f;
    D2D1_RECT_F cov_rc{L.info_left, cov_y, L.info_left + cov_sz, cov_y + cov_sz};
    if (cur) {
      std::string pic_key = !player.active_cover().empty()
                                ? player.active_cover()
                                : (!cur->pic.empty() ? cur->pic : ((cur->kind == "library" && cur->has_cover) ? cur->rid : std::string()));
      ID2D1Bitmap* bmp = img_cache.get_or_request(pic_key, cur->kind == "library");
      if (bmp) {
        brush->SetColor(theme.surface_hover);
        dc->FillRoundedRectangle(D2D1::RoundedRect(cov_rc, cov_r, cov_r), brush);
        Microsoft::WRL::ComPtr<ID2D1BitmapBrush> bmp_brush;
        if (SUCCEEDED(dc->CreateBitmapBrush(bmp, bmp_brush.GetAddressOf())) && bmp_brush) {
          auto bsz = bmp->GetSize();
          if (bsz.width > 0.0f && bsz.height > 0.0f) {
            bmp_brush->SetTransform(
                D2D1::Matrix3x2F::Scale((cov_rc.right - cov_rc.left) / bsz.width,
                                        (cov_rc.bottom - cov_rc.top) / bsz.height) *
                D2D1::Matrix3x2F::Translation(cov_rc.left, cov_rc.top));
            dc->FillRoundedRectangle(D2D1::RoundedRect(cov_rc, cov_r, cov_r), bmp_brush.Get());
          }
        } else {
          dc->DrawBitmap(bmp, cov_rc);
        }
      } else {
        draw_cover_placeholder(dc, brush, icons_, cov_rc, cov_r, cur->kind, theme);
      }
    } else {
      draw_cover_placeholder(dc, brush, icons_, cov_rc, cov_r, "", theme);
    }
    brush->SetColor(now_active ? theme.accent : theme.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(cov_rc, cov_r, cov_r), brush, now_active ? 1.5f : 1.0f);

    float text_left = cov_rc.right + (L.is_narrow ? 8.0f : 10.0f);
    if (info_right > text_left + 20.0f) {
      float cy = (L.ctrl_top + L.ctrl_bot) * 0.5f;
      std::wstring title = cur ? utf8_to_wide(cur->title) : tr(L"未在播放", L"Not Playing");
      brush->SetColor(theme.text_primary);
      dc->DrawText(title.c_str(), static_cast<UINT32>(title.size()), left_fmt,
                   D2D1::RectF(text_left, cy - 17.5f, info_right - 4.0f, cy + 0.5f), brush);

      std::wstring sub = cur ? utf8_to_wide(cur->player_subtitle()) : tr(L"独乐乐 · 不如众乐乐", L"One World · One Rhythm");
      brush->SetColor(theme.text_secondary);
      dc->DrawText(sub.c_str(), static_cast<UINT32>(sub.size()), sub_fmt,
                   D2D1::RectF(text_left, cy + 1.5f, info_right - 4.0f, cy + 17.5f), brush);
    }
  }

  auto draw_tab = [&](D2D1_RECT_F tr, MainTab t) {
    bool active = (active_overlay == 0 && active_tab == t);
    bool hov = (!active && hover_action == tab_hit_action(t));
    if (active || hov) {
      D2D1_COLOR_F bg = active ? theme.accent_soft : theme.surface_hover;
      if (hov) bg.a *= 0.72f;
      brush->SetColor(bg);
      float rad = L.is_narrow ? 14.0f : 16.0f;
      dc->FillRoundedRectangle(D2D1::RoundedRect(tr, rad, rad), brush);
    }
    brush->SetColor(active ? theme.accent : (hov ? theme.text_primary : theme.text_secondary));
    const float ico_h = L.is_narrow ? 20.0f : 22.0f;
    const float ico_sz = L.is_narrow ? 18.0f : 20.0f;
    const float gap = L.is_narrow ? 2.0f : 3.0f;
    const float lbl_h = L.is_narrow ? 14.0f : 15.0f;
    const float total_h = ico_h + gap + lbl_h;
    const float top_y = (tr.top + tr.bottom - total_h) * 0.5f;
    D2D1_RECT_F ico_rc{tr.left, top_y, tr.right, top_y + ico_h};
    IconKind ik = tab_icon(t);
    float sw = (ik == IconKind::Globe) ? (active ? 1.75f : 1.55f) : (active ? 2.0f : 1.75f);
    icons_.draw(dc, brush, ico_rc, ik, ico_sz, sw);
    D2D1_RECT_F lbl_rc{tr.left, top_y + ico_h + gap, tr.right, top_y + total_h};
    const wchar_t* lbl = tab_label(t);
    dc->DrawText(lbl, static_cast<UINT32>(wcslen(lbl)), tab_fmt_.Get(), lbl_rc, brush);
  };

  if (!L.is_narrow) {
    brush->SetColor(theme.border);
    dc->DrawLine(D2D1::Point2F(L.tx, bounds_.top + 16.0f),
                 D2D1::Point2F(L.tx, bounds_.bottom - 16.0f), brush, 1.0f);
  }
  for (size_t i = 0; i < tab_order_.size(); ++i) {
    draw_tab(tab_rect(bounds_, L, i, tab_order_.size()), tab_order_[i]);
  }

  auto draw_pill = [&](D2D1_RECT_F r, const std::wstring& txt, bool highlight = false, bool hov = false, bool disabled = false) {
    float rad = (r.bottom - r.top) * 0.5f;
    if (hov && !disabled) {
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush);
    }
    D2D1_COLOR_F col = highlight ? theme.accent : (hov && !disabled ? theme.text_primary : theme.text_secondary);
    if (disabled) col.a *= 0.38f;
    brush->SetColor(col);
    dc->DrawText(txt.c_str(), static_cast<UINT32>(txt.size()), fmt, r, brush);
  };
  auto draw_btn_icon = [&](D2D1_RECT_F r, IconKind k, bool highlight = false, float sz = 18.0f, bool hov = false, bool disabled = false) {
    float rad = std::min(r.right - r.left, r.bottom - r.top) * 0.5f;
    if (hov && !disabled) {
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush);
    }
    D2D1_COLOR_F col = highlight ? theme.accent : (hov && !disabled ? theme.text_primary : theme.text_secondary);
    if (disabled) col.a *= 0.38f;
    brush->SetColor(col);
    icons_.draw(dc, brush, r, k, sz, highlight ? 2.05f : 1.85f);
  };

  draw_btn_icon(L.queue_rc, IconKind::Queue, (active_overlay & 2) != 0, 18.0f, hover_action == DockHitAction::ToggleQueue);
  if (!L.ov.vol_slider_hidden) {
    float cy = (L.ctrl_top + L.ctrl_bot) * 0.5f;
    brush->SetColor(theme.border);
    dc->FillRoundedRectangle(D2D1::RoundedRect({L.vol_rc.left, cy - 2.0f, L.vol_rc.right, cy + 2.0f}, 2.0f, 2.0f), brush);
    float vol_ratio = static_cast<float>(std::clamp(personal.volume, 0.0, 1.0));
    if (vol_ratio > 0.0f) {
      brush->SetColor(theme.accent);
      dc->FillRoundedRectangle(D2D1::RoundedRect({L.vol_rc.left, cy - 2.0f, L.vol_rc.left + 64.0f * vol_ratio, cy + 2.0f}, 2.0f, 2.0f), brush);
    }
    brush->SetColor(theme.accent);
    dc->FillEllipse(D2D1::Ellipse({L.vol_rc.left + 64.0f * vol_ratio, cy}, 4.5f, 4.5f), brush);
  }
  if (!L.ov.vol_mute_hidden) {
    draw_btn_icon(L.mute_rc, personal.muted() ? IconKind::VolMute : IconKind::Vol, personal.muted(), 16.0f, hover_action == DockHitAction::ToggleMute);
  }
  if (!L.ov.sleep_hidden) {
    draw_btn_icon(L.sleep_rc, IconKind::Sleep, player.sleep_minutes() > 0, 18.0f, hover_action == DockHitAction::CycleSleep);
  }
  if (!L.ov.speed_hidden) {
    const bool is_live_ctrl = (cur && cur->kind == "radio");
    draw_pill(L.speed_rc, is_live_ctrl ? L"1.0x" : utf8_to_wide(format_speed_label(player.current_speed())),
              !is_live_ctrl && std::fabs(player.current_speed() - 1.0) > 0.01, hover_action == DockHitAction::CycleSpeed, is_live_ctrl);
  }
  if (!L.ov.loop_hidden) {
    IconKind mk = IconKind::Repeat;
    if (personal.play_mode == PlayMode::Single) mk = IconKind::Repeat1;
    else if (personal.play_mode == PlayMode::Shuffle) mk = IconKind::Shuffle;
    else if (personal.play_mode == PlayMode::Order) mk = IconKind::Order;
    draw_btn_icon(L.mode_rc, mk, personal.play_mode != PlayMode::List, 18.0f, hover_action == DockHitAction::CycleMode);
  }
  if (!L.compact) {
    bool can_lrc = cur && cur->kind != "radio" && cur->kind != "podcast";
    draw_btn_icon(L.lrc_rc, IconKind::Lyric, (active_overlay & 1) != 0, 18.0f, hover_action == DockHitAction::ToggleLyrics, !can_lrc);
  }

  if (!L.ov.fav_hidden) {
    bool cur_fav = cur && (cur->kind == "radio"
                               ? personal.is_radio_subscribed(cur->canonical_key(), cur->url)
                               : personal.is_favorite(cur->canonical_key()));
    if (cur && hover_action == DockHitAction::ToggleFav) {
      float r = (L.fav_rc.bottom - L.fav_rc.top) * 0.5f;
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(L.fav_rc, r, r), brush);
    }
    D2D1_COLOR_F fav_c = cur_fav ? theme.accent : (cur && hover_action == DockHitAction::ToggleFav ? theme.text_primary : theme.text_secondary);
    if (!cur) fav_c.a *= 0.38f;
    brush->SetColor(fav_c);
    icons_.draw(dc, brush, L.fav_rc, cur_fav ? IconKind::HeartFill : IconKind::Heart, 18.0f);
  }

  bool has_q = !personal.queue.empty();
  if (has_q && hover_action == DockHitAction::Prev) {
    float r = (L.prev_rc.bottom - L.prev_rc.top) * 0.5f;
    brush->SetColor(theme.surface_hover);
    dc->FillRoundedRectangle(D2D1::RoundedRect(L.prev_rc, r, r), brush);
  }
  D2D1_COLOR_F pc = theme.text_primary; if (!has_q) pc.a *= 0.38f;
  brush->SetColor(pc);
  icons_.draw(dc, brush, L.prev_rc, IconKind::Prev, 18.0f);
  if (has_q && hover_action == DockHitAction::Next) {
    float r = (L.next_rc.bottom - L.next_rc.top) * 0.5f;
    brush->SetColor(theme.surface_hover);
    dc->FillRoundedRectangle(D2D1::RoundedRect(L.next_rc, r, r), brush);
  }
  D2D1_COLOR_F nc = theme.text_primary; if (!has_q) nc.a *= 0.38f;
  brush->SetColor(nc);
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
  if (hover_action == DockHitAction::PlayPause) {
    brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.16f));
    dc->FillRoundedRectangle(D2D1::RoundedRect(L.play_rc, L.pw * 0.5f, L.pw * 0.5f), brush);
  }
  brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f));
  icons_.draw(dc, brush, L.play_rc, (player.is_playing() || player.is_buffering()) ? IconKind::Pause : IconKind::Play, L.is_narrow ? 18.0f : 20.0f);

}

}  // namespace muziko
