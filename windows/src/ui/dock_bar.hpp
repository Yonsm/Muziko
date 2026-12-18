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

/// 宽屏单条合一 Dock（Tab 导航 + 播放控制 + 进度条 + 快捷开关）。
class DockBar {
 public:
  static constexpr float kHeight = 84.0f;
  static constexpr float kNarrowHeight = 160.0f;
  static constexpr float kNarrowBreakW = 688.0f;       // 720 - 32（Dock 自身宽 = 内容宽 - 2*hpad）
  static constexpr float kCompactWideBreakW = 1088.0f; // 1120 - 32
  static constexpr float kCompactDockMaxW = 406.0f;    // 430 - 24（超窄屏 hpad = 12）

  static float height_for_width(float width) {
    return width < kNarrowBreakW ? kNarrowHeight : kHeight;
  }

  void set_bounds(D2D1_RECT_F bounds) { bounds_ = bounds; }
  D2D1_RECT_F bounds() const { return bounds_; }
  void set_tab_order(std::vector<MainTab> order) {
    if (!order.empty()) tab_order_ = std::move(order);
  }
  const std::vector<MainTab>& tab_order() const { return tab_order_; }

  DockOverflow overflow() const;
  DockHitResult hit_test(float x, float y) const;
  double seek_ratio_for_x(float x) const;
  double volume_ratio_for_x(float x) const;
  void reset_device_resources() { brush_.Reset(); cached_dc_ = nullptr; icons_.reset(); }
  const IconRenderer& icons() const { return icons_; }

  void render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
              ImageCache& img_cache, const ThemePalette& theme,
              MainTab active_tab, const PlaybackController& player,
              const UserStore& personal,
              DockHitAction hover_action = DockHitAction::None,
              int active_overlay = 0) const;

 private:
  bool ensure_resources(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite) const;

  D2D1_RECT_F bounds_{};
  std::vector<MainTab> tab_order_ = {
      MainTab::Discover, MainTab::Library, MainTab::Podcast, MainTab::Radio, MainTab::Mine};
  mutable ID2D1DeviceContext* cached_dc_ = nullptr;
  mutable Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> tab_fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> left_fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> sub_fmt_;
  mutable Microsoft::WRL::ComPtr<IDWriteTextFormat> time_fmt_;
  mutable IconRenderer icons_;
};

}  // namespace muziko
