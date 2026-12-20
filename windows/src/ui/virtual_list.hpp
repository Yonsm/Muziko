#pragma once

#include "core/models.hpp"
#include "gfx/image_cache.hpp"
#include "store/user_store.hpp"
#include "ui/icons.hpp"
#include "ui/theme.hpp"

#include <d2d1_1.h>
#include <dwrite_1.h>
#include <wrl/client.h>

#include <cstdint>
#include <functional>
#include <vector>

namespace muziko {

enum class ListHitAction { None, PlayRow, PlayCover, RowAction, EmptyAction, FooterAction, DragHandle };

struct ListHitResult {
  ListHitAction action = ListHitAction::None;
  int index = -1;
};

/// 自研 Direct2D 虚拟化列表：只渲染可视区域行，支持阻尼惯性滚动。
class VirtualList {
 public:
  static constexpr float kRowHeight = 70.0f;
  static constexpr float kQueueRowHeight = kRowHeight;
  float row_height() const { return queue_mode_ ? kQueueRowHeight : kRowHeight; }

  void set_items(std::vector<TrackItem> items, bool reset_scroll = true);
  void append_items(std::vector<TrackItem> more_items);
  bool update_item_pic(const std::string& key, const std::string& pic) {
    bool hit = false;
    for (auto& t : items_) if (t.pic.empty() && t.canonical_key() == key) { t.pic = pic; hit = true; }
    return hit;
  }
  const std::vector<TrackItem>& items() const { return items_; }
  bool has_downloadable() const { return has_downloadable_; }

  void set_bounds(D2D1_RECT_F bounds);
  D2D1_RECT_F bounds() const { return bounds_; }
  void set_scrollbar_right(float x) { sb_right_x_ = x; }
  void set_top_inset(float inset);
  float top_inset() const { return top_inset_; }
  void set_bottom_inset(float inset);
  void set_queue_mode(bool queue_mode);
  bool queue_mode() const { return queue_mode_; }
  void set_drag_state(int from_idx, int target_idx) {
    drag_from_idx_ = from_idx;
    drag_target_idx_ = target_idx;
  }
  int insertion_index_at_y(float dip_y) const;

  void on_wheel(float delta_y);
  bool step_inertia();  // 返回 true 表示仍在惯性滑动中
  uint32_t scrollbar_wait_ms() const;
  void scroll_to_index(int idx);
  void scroll_to_index_centered(int idx);
  bool is_index_visible(int idx) const;
  float scroll_y() const { return scroll_y_; }
  void scroll_to_top() { scroll_y_ = 0.0f; velocity_y_ = 0.0f; smooth_top_ = false; }
  void smooth_scroll_to_top();
  void set_scroll_y(float y);
  void set_loading(bool loading) { loading_ = loading; }
  bool is_loading() const { return loading_; }
  bool is_near_bottom(float threshold_px = kRowHeight * 3.0f) const;
  void set_on_near_bottom(std::function<void()> cb) { on_near_bottom_ = std::move(cb); }
  void set_has_more(bool has_more) { has_more_ = has_more; }

  bool on_mouse_move(float x, float y);
  bool on_mouse_leave();
  bool begin_scrollbar_drag(float x, float y);
  bool update_scrollbar_drag(float y);
  void end_scrollbar_drag();
  bool is_scrollbar_dragging() const { return sb_dragging_; }
  int hover_idx() const { return hover_idx_; }
  ListHitResult hit_test(float x, float y) const;

  void set_error(std::string msg) { error_msg_ = std::move(msg); }
  bool has_error() const { return !error_msg_.empty(); }
  void set_loading_feed(std::string url) { loading_feed_url_ = std::move(url); }
  bool has_loading_feed() const { return !loading_feed_url_.empty(); }
  void set_empty_state(std::wstring msg, std::wstring action_label = L"") {
    empty_msg_ = std::move(msg);
    empty_action_label_ = std::move(action_label);
  }
  void set_footer(std::wstring label, bool loading = false) {
    if (footer_label_ == label && footer_loading_ == loading) return;
    footer_label_ = std::move(label);
    footer_loading_ = loading;
    clamp_scroll();
  }
  void reset_device_resources() { brush_.Reset(); bmp_brush_.Reset(); cached_dc_ = nullptr; icons_.reset(); cached_footer_label_.clear(); }

  void render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
              ImageCache& img_cache, const ThemePalette& theme,
              const std::string& active_key,
              const std::vector<VIPStatus>* vips = nullptr,
              bool is_queue_mode = false,
              bool show_badge = false,
              const std::map<std::string, ProgressEntry>* progress = nullptr,
              bool is_playing = false,
              const std::string& active_coll_key = "",
              int active_index = -1);

 private:
  struct CachedRowText {
    std::wstring title;
    std::wstring sub;
    std::wstring badge;
    std::wstring vip;
    float badge_w = 0.0f;
    bool ready = false;
  };

  int col_count() const;
  int row_count() const;
  int hit_cell(float x, float y, float& cell_r, float* cell_l_out = nullptr) const;
  float scrollbar_right() const { return sb_right_x_ > 0.0f ? sb_right_x_ : (bounds_.right - 2.5f); }
  bool is_scrollbar_visible() const;
  bool scrollbar_metrics(float& sb_top, float& sb_track_h, float& thumb_y, float& thumb_h, float& mscroll) const;
  float max_scroll() const;
  void clamp_scroll();
  void maybe_trigger_near_bottom();
  bool ensure_resources(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite);

  std::vector<TrackItem> items_;
  bool has_downloadable_ = false;
  std::vector<CachedRowText> text_cache_;
  D2D1_RECT_F bounds_{};
  float top_inset_ = 0.0f;
  float bottom_inset_ = 0.0f;
  float scroll_y_ = 0.0f;
  float velocity_y_ = 0.0f;
  bool smooth_top_ = false;
  bool loading_ = false;
  int hover_idx_ = -1;
  bool hover_action_ = false;
  bool sb_hover_ = false;
  bool sb_dragging_ = false;
  float sb_drag_offset_ = 0.0f;
  float sb_right_x_ = 0.0f;
  uint64_t sb_active_ms_ = 0;
  bool queue_mode_ = false;
  int drag_from_idx_ = -1;
  int drag_target_idx_ = -1;
  std::string error_msg_;
  std::string loading_feed_url_;
  std::wstring empty_msg_ = tr(L"暂无曲目", L"No tracks");
  std::wstring empty_action_label_;
  D2D1_RECT_F empty_action_rc_{};
  std::wstring footer_label_;
  mutable std::wstring cached_footer_label_;
  mutable float cached_footer_w_ = 128.0f;
  bool footer_loading_ = false;
  bool has_more_ = false;
  bool near_bottom_in_flight_ = false;
  uint64_t last_near_bottom_ms_ = 0;
  std::function<void()> on_near_bottom_;
  mutable D2D1_RECT_F footer_rc_{};

  ID2D1DeviceContext* cached_dc_ = nullptr;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush_;
  Microsoft::WRL::ComPtr<ID2D1BitmapBrush> bmp_brush_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> title_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> title_active_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> empty_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> sub_fmt_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> badge_fmt_;
  mutable IconRenderer icons_;
};

}  // namespace muziko
