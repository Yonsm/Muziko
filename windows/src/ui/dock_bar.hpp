#pragma once

#include "audio/player.hpp"
#include "gfx/image_cache.hpp"
#include "ui/icons.hpp"
#include "ui/theme.hpp"

#include <d2d1_1.h>
#include <dwrite_1.h>
#include <wrl/client.h>

#include <vector>

namespace muziko {

enum class MainTab { Discover = 0, Library = 1, Podcast = 2, Radio = 3, Mine = 4 };

enum class DockHitAction {
  None,
  TabDiscover,
  TabLibrary,
  TabPodcast,
  TabRadio,
  TabMine,
  ToggleFav,
  Prev,
  PlayPause,
  Next,
  Seek,
  OpenNowPlaying,
  ToggleLyrics,
  CycleMode,
  CycleSpeed,
  CycleSleep,
  ToggleMute,
  SetVolume,
  ToggleQueue,
};

struct DockHitResult {
  DockHitAction action = DockHitAction::None;
  double seek_ratio = 0.0;
};

struct DockOverflow {
  bool fav_hidden = false;
  bool loop_hidden = false;
  bool speed_hidden = false;
  bool sleep_hidden = false;
  bool vol_mute_hidden = false;
  bool vol_slider_hidden = false;
};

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

/// 宽屏单条合一 Dock（Tab 导航 + 播放控制 + 进度条 + 快捷开关）。
class DockBar {
 public:
  static constexpr float kHeight = 84.0f;
  static constexpr float kNarrowHeight = 160.0f;
  static constexpr float kNarrowBreakW = 720.0f;
  static constexpr float kCompactWideBreakW = 1120.0f;
  static constexpr float kCompactMaxW = 430.0f;

  static float height_for_width(float client_w) {
    return client_w < kNarrowBreakW ? kNarrowHeight : kHeight;
  }

  void set_bounds(D2D1_RECT_F bounds, float client_w = 0.0f) {
    float eff_w = client_w > 0.0f ? client_w : (bounds.right - bounds.left);
    if (bounds_.left == bounds.left && bounds_.top == bounds.top &&
        bounds_.right == bounds.right && bounds_.bottom == bounds.bottom &&
        client_w_ == eff_w) {
      return;
    }
    bounds_ = bounds;
    client_w_ = eff_w;
    layout_dirty_ = true;
  }
  D2D1_RECT_F bounds() const { return bounds_; }
  void set_tab_order(std::vector<MainTab> order) {
    if (!order.empty() && order != tab_order_) {
      tab_order_ = std::move(order);
      layout_dirty_ = true;
    }
  }
  const std::vector<MainTab>& tab_order() const { return tab_order_; }

  DockOverflow overflow() const;
  DockHitResult hit_test(float x, float y) const;
  double seek_ratio_for_x(float x) const;
  double volume_ratio_for_x(float x) const;
  void reset_device_resources() { brush_.Reset(); bmp_brush_.Reset(); cached_dc_ = nullptr; icons_.reset(); }
  const IconRenderer& icons() const { return icons_; }

  void render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
              ImageCache& img_cache, const ThemePalette& theme,
              MainTab active_tab, const PlaybackController& player,
              const UserStore& personal,
              DockHitAction hover_action = DockHitAction::None,
              int active_overlay = 0) const;

 private:
  bool ensure_resources(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite) const;
  const DockLayout& cached_layout() const;

  D2D1_RECT_F bounds_{};
  float client_w_ = 0.0f;
  mutable bool layout_dirty_ = true;
  mutable DockLayout layout_cache_{};
  std::vector<MainTab> tab_order_ = {
      MainTab::Discover, MainTab::Library, MainTab::Podcast, MainTab::Radio, MainTab::Mine};
  mutable ID2D1DeviceContext* cached_dc_ = nullptr;
  mutable Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush_;
  mutable Microsoft::WRL::ComPtr<ID2D1BitmapBrush> bmp_brush_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> tab_fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> left_fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> sub_fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> time_fmt_;
  mutable IconRenderer icons_;
};

}  // namespace muziko
