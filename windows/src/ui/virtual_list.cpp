#include "ui/virtual_list.hpp"
#include "core/muziko_bridge.hpp"

#include <wrl/client.h>

#include <algorithm>
#include <cmath>

namespace muziko {

void VirtualList::set_items(std::vector<TrackItem> items, bool reset_scroll) {
  items_ = std::move(items);
  has_downloadable_ = std::any_of(items_.begin(), items_.end(),
                                  [](const TrackItem& t) { return t.is_downloadable(); });
  text_cache_.assign(items_.size(), CachedRowText{});
  if (reset_scroll) {
    scroll_y_ = 0.0f;
    velocity_y_ = 0.0f;
    smooth_top_ = false;
  }
  hover_idx_ = -1;
  hover_action_ = false;
  drag_from_idx_ = -1;
  drag_target_idx_ = -1;
  clamp_scroll();
}

void VirtualList::append_items(std::vector<TrackItem> more_items) {
  items_.reserve(items_.size() + more_items.size());
  for (auto& item : more_items) {
    if (!has_downloadable_ && item.is_downloadable()) has_downloadable_ = true;
    items_.push_back(std::move(item));
  }
  text_cache_.resize(items_.size());
  clamp_scroll();
}

void VirtualList::set_bounds(D2D1_RECT_F bounds) {
  bounds_ = bounds;
  clamp_scroll();
}

void VirtualList::set_top_inset(float inset) {
  top_inset_ = std::max(0.0f, inset);
  clamp_scroll();
}

void VirtualList::set_bottom_inset(float inset) {
  bottom_inset_ = std::max(0.0f, inset);
  clamp_scroll();
}

void VirtualList::set_queue_mode(bool queue_mode) {
  if (queue_mode_ == queue_mode) return;
  queue_mode_ = queue_mode;
  if (!queue_mode_) {
    drag_from_idx_ = -1;
    drag_target_idx_ = -1;
  }
  clamp_scroll();
}

int VirtualList::insertion_index_at_y(float dip_y) const {
  int n = static_cast<int>(items_.size());
  if (n <= 0) return 0;
  float rh = row_height();
  float rel = dip_y - (bounds_.top + top_inset_ + 10.0f) + scroll_y_;
  int idx = static_cast<int>(std::floor(rel / rh + 0.5f));
  return std::clamp(idx, 0, n);
}

int VirtualList::col_count() const {
  if (queue_mode_) return 1;
  float w = bounds_.right - bounds_.left;
  return w >= 1164.0f ? 3 : (w >= 684.0f ? 2 : 1);
}

int VirtualList::row_count() const {
  int cols = col_count();
  return (static_cast<int>(items_.size()) + cols - 1) / cols;
}

int VirtualList::hit_cell(float x, float y, float& cell_r, float* cell_l_out) const {
  int cols = col_count();
  float inner_l = bounds_.left + 12.0f, inner_r = bounds_.right - (queue_mode_ ? 16.0f : 14.0f);
  constexpr float kGap = 12.0f;
  float cell_w = (inner_r - inner_l - kGap * static_cast<float>(cols - 1)) / static_cast<float>(cols);
  if (cell_w <= 1.0f || x < inner_l || x > inner_r) return -1;
  float rh = row_height();
  float rel_y = y - (bounds_.top + top_inset_ + 10.0f) + scroll_y_;
  if (rel_y < 0.0f) return -1;
  int row = static_cast<int>(rel_y / rh);
  int col = std::clamp(static_cast<int>((x - inner_l) / (cell_w + kGap)), 0, cols - 1);
  float cell_l = inner_l + static_cast<float>(col) * (cell_w + kGap);
  cell_r = cell_l + cell_w;
  if (cell_l_out) *cell_l_out = cell_l;
  if (x < cell_l || x > cell_r) return -1;
  int idx = row * cols + col;
  return (idx >= 0 && idx < static_cast<int>(items_.size())) ? idx : -1;
}

float VirtualList::max_scroll() const {
  float view_h = std::max(0.0f, bounds_.bottom - bounds_.top);
  float total_h = top_inset_ + 20.0f + static_cast<float>(row_count()) * row_height() +
                  (!items_.empty() && !footer_label_.empty() ? 56.0f : 0.0f) + bottom_inset_;
  return std::max(0.0f, total_h - view_h);
}

void VirtualList::clamp_scroll() {
  scroll_y_ = std::clamp(scroll_y_, 0.0f, max_scroll());
}

void VirtualList::on_wheel(float delta_y) {
  smooth_top_ = false;
  sb_active_ms_ = GetTickCount64();
  // delta_y > 0 表示向上滚，内容向下移（scroll_y 减小）
  velocity_y_ -= delta_y * 0.42f;
  velocity_y_ = std::clamp(velocity_y_, -65.0f, 65.0f);
  if (delta_y < 0.0f) {
    maybe_trigger_near_bottom();
  }
}

void VirtualList::smooth_scroll_to_top() {
  if (scroll_y_ <= 1.0f) {
    scroll_y_ = 0.0f;
    velocity_y_ = 0.0f;
    smooth_top_ = false;
    return;
  }
  sb_active_ms_ = GetTickCount64();
  velocity_y_ = 0.0f;
  smooth_top_ = true;
}

bool VirtualList::is_scrollbar_visible() const {
  if (sb_dragging_ || sb_hover_) return true;
  return sb_active_ms_ > 0 && (GetTickCount64() - sb_active_ms_) < 1350ULL;
}

uint32_t VirtualList::scrollbar_wait_ms() const {
  if (sb_dragging_ || sb_hover_ || sb_active_ms_ == 0 || max_scroll() <= 1.0f) return 0U;
  uint64_t age = GetTickCount64() - sb_active_ms_;
  if (age < 900ULL) return static_cast<uint32_t>(900ULL - age + 16ULL);
  if (age < 1350ULL) return 16U;
  return 0U;
}

bool VirtualList::step_inertia() {
  bool moving = false;
  if (smooth_top_) {
    if (scroll_y_ <= 0.8f) {
      scroll_y_ = 0.0f;
      smooth_top_ = false;
    } else {
      float step = std::max(2.5f, scroll_y_ * 0.24f);
      scroll_y_ = std::max(0.0f, scroll_y_ - step);
      sb_active_ms_ = GetTickCount64();
      moving = scroll_y_ > 0.0f;
    }
  } else if (std::fabs(velocity_y_) >= 0.15f) {
    float prev = scroll_y_;
    scroll_y_ += velocity_y_;
    clamp_scroll();
    if (scroll_y_ > prev) {
      maybe_trigger_near_bottom();
    }
    if (scroll_y_ == prev) {
      if (velocity_y_ > 0.0f) maybe_trigger_near_bottom();
      velocity_y_ = 0.0f;
    } else {
      sb_active_ms_ = GetTickCount64();
      velocity_y_ *= 0.88f;
      moving = true;
    }
  } else {
    velocity_y_ = 0.0f;
  }
  return moving;
}

void VirtualList::set_scroll_y(float y) {
  smooth_top_ = false;
  float prev = scroll_y_;
  scroll_y_ = y;
  velocity_y_ = 0.0f;
  clamp_scroll();
  if (std::fabs(scroll_y_ - prev) > 0.5f) sb_active_ms_ = GetTickCount64();
  if (scroll_y_ > prev) {
    maybe_trigger_near_bottom();
  }
}

void VirtualList::scroll_to_index(int idx) {
  if (idx < 0 || idx >= static_cast<int>(items_.size())) return;
  float rh = row_height();
  float y = top_inset_ + static_cast<float>(idx / col_count()) * rh;
  float view_h = std::max(rh, (bounds_.bottom - bounds_.top) - bottom_inset_);
  if (y < scroll_y_) scroll_y_ = y;
  else if (y + rh > scroll_y_ + view_h) scroll_y_ = y + rh - view_h;
  velocity_y_ = 0.0f;
  clamp_scroll();
}

void VirtualList::scroll_to_index_centered(int idx) {
  if (idx < 0 || idx >= static_cast<int>(items_.size())) return;
  float rh = row_height();
  float y = top_inset_ + static_cast<float>(idx / col_count()) * rh;
  float view_h = std::max(rh, (bounds_.bottom - bounds_.top) - bottom_inset_);
  scroll_y_ = y - (view_h - rh) * 0.5f;
  velocity_y_ = 0.0f;
  clamp_scroll();
}

bool VirtualList::is_index_visible(int idx) const {
  if (idx < 0 || idx >= static_cast<int>(items_.size())) return true;
  float rh = row_height();
  float y = top_inset_ + static_cast<float>(idx / col_count()) * rh;
  float view_h = std::max(rh, (bounds_.bottom - bounds_.top) - bottom_inset_);
  return (y + rh) > (scroll_y_ + 16.0f) && y < (scroll_y_ + view_h - 16.0f);
}

bool VirtualList::is_near_bottom(float threshold_px) const {
  float mscroll = max_scroll();
  if (mscroll <= 0.0f) return false;
  return (mscroll - scroll_y_) <= threshold_px;
}

void VirtualList::maybe_trigger_near_bottom() {
  if (!on_near_bottom_ || !has_more_ || footer_loading_ || items_.empty() || near_bottom_in_flight_) {
    return;
  }
  if (!is_near_bottom(kRowHeight * 3.0f)) {
    return;
  }
  uint64_t now = GetTickCount64();
  if (now - last_near_bottom_ms_ < 350ULL) {
    return;
  }
  near_bottom_in_flight_ = true;
  last_near_bottom_ms_ = now;
  on_near_bottom_();
  near_bottom_in_flight_ = false;
}

bool VirtualList::scrollbar_metrics(float& sb_top, float& sb_track_h, float& thumb_y, float& thumb_h, float& mscroll) const {
  mscroll = max_scroll();
  if (mscroll <= 1.0f) return false;
  float view_h = std::max(1.0f, bounds_.bottom - bounds_.top);
  float rh = row_height();
  sb_top = bounds_.top + 6.0f;
  float sb_bottom = std::max(sb_top + 40.0f, bounds_.bottom - bottom_inset_ - 6.0f);
  sb_track_h = std::max(40.0f, sb_bottom - sb_top);
  float total_h = top_inset_ + 20.0f + static_cast<float>(row_count()) * rh + (!items_.empty() && !footer_label_.empty() ? 56.0f : 0.0f) + bottom_inset_;
  float ratio = view_h / std::max(view_h, total_h);
  thumb_h = std::clamp(sb_track_h * ratio, 28.0f, sb_track_h);
  thumb_y = sb_top + (scroll_y_ / mscroll) * (sb_track_h - thumb_h);
  return true;
}

bool VirtualList::begin_scrollbar_drag(float x, float y) {
  float sb_top = 0.0f, sb_track_h = 0.0f, thumb_y = 0.0f, thumb_h = 0.0f, mscroll = 0.0f;
  if (!scrollbar_metrics(sb_top, sb_track_h, thumb_y, thumb_h, mscroll)) return false;
  float sbr = scrollbar_right();
  if (x < sbr - 12.0f || x > sbr + 6.0f || y < sb_top - 4.0f || y > sb_top + sb_track_h + 4.0f) {
    return false;
  }
  sb_dragging_ = true;
  sb_hover_ = true;
  sb_active_ms_ = GetTickCount64();
  velocity_y_ = 0.0f;
  smooth_top_ = false;
  if (y >= thumb_y && y <= thumb_y + thumb_h) {
    sb_drag_offset_ = y - thumb_y;
  } else {
    sb_drag_offset_ = thumb_h * 0.5f;
    update_scrollbar_drag(y);
  }
  return true;
}

bool VirtualList::update_scrollbar_drag(float y) {
  if (!sb_dragging_) return false;
  float sb_top = 0.0f, sb_track_h = 0.0f, thumb_y = 0.0f, thumb_h = 0.0f, mscroll = 0.0f;
  if (!scrollbar_metrics(sb_top, sb_track_h, thumb_y, thumb_h, mscroll)) return false;
  float travel = std::max(1.0f, sb_track_h - thumb_h);
  float next_thumb = std::clamp(y - sb_drag_offset_ - sb_top, 0.0f, travel);
  float prev = scroll_y_;
  scroll_y_ = (next_thumb / travel) * mscroll;
  clamp_scroll();
  sb_active_ms_ = GetTickCount64();
  maybe_trigger_near_bottom();
  return std::fabs(scroll_y_ - prev) > 0.1f;
}

void VirtualList::end_scrollbar_drag() {
  sb_dragging_ = false;
  sb_active_ms_ = GetTickCount64();
}

bool VirtualList::on_mouse_move(float x, float y) {
  int prev_idx = hover_idx_;
  bool prev_act = hover_action_;
  bool prev_sb = sb_hover_;
  float sb_top = 0.0f, sb_track_h = 0.0f, thumb_y = 0.0f, thumb_h = 0.0f, mscroll = 0.0f;
  float sbr = scrollbar_right();
  bool on_sb = scrollbar_metrics(sb_top, sb_track_h, thumb_y, thumb_h, mscroll) &&
               x >= sbr - 12.0f && x <= sbr + 6.0f &&
               y >= sb_top - 4.0f && y <= sb_top + sb_track_h + 4.0f;
  sb_hover_ = sb_dragging_ || on_sb;
  if (prev_sb && !sb_hover_ && !sb_dragging_) sb_active_ms_ = GetTickCount64();
  if (on_sb) {
    sb_active_ms_ = GetTickCount64();
    hover_idx_ = -1;
    hover_action_ = false;
    return prev_idx != hover_idx_ || prev_act != hover_action_ || prev_sb != sb_hover_;
  }
  if (x < bounds_.left || x > bounds_.right || y < bounds_.top || y > bounds_.bottom) {
    hover_idx_ = -1;
    hover_action_ = false;
    return prev_idx != hover_idx_ || prev_act != hover_action_ || prev_sb != sb_hover_;
  }
  float cell_r = 0.0f;
  int idx = hit_cell(x, y, cell_r);
  if (idx < 0) {
    hover_idx_ = -1;
    hover_action_ = false;
    return prev_idx != hover_idx_ || prev_act != hover_action_ || prev_sb != sb_hover_;
  }
  hover_idx_ = idx;
  hover_action_ = x >= cell_r - 36.0f && x <= cell_r - 2.0f;
  return prev_idx != hover_idx_ || prev_act != hover_action_ || prev_sb != sb_hover_;
}

bool VirtualList::on_mouse_leave() {
  bool left_sb = (sb_hover_ && !sb_dragging_);
  bool changed = (hover_idx_ != -1 || hover_action_ || left_sb);
  hover_idx_ = -1;
  hover_action_ = false;
  if (left_sb) {
    sb_hover_ = false;
    sb_active_ms_ = GetTickCount64();
  }
  return changed;
}

ListHitResult VirtualList::hit_test(float x, float y) const {
  if (x < bounds_.left || x > bounds_.right || y < bounds_.top || y > bounds_.bottom) {
    return {};
  }
  if (items_.empty()) {
    if ((!error_msg_.empty() || !empty_action_label_.empty()) &&
        x >= empty_action_rc_.left && x <= empty_action_rc_.right &&
        y >= empty_action_rc_.top && y <= empty_action_rc_.bottom) {
      return {ListHitAction::EmptyAction, -1};
    }
    return {};
  }
  if (!footer_label_.empty() && !footer_loading_ &&
      x >= footer_rc_.left && x <= footer_rc_.right &&
      y >= footer_rc_.top && y <= footer_rc_.bottom) {
    return {ListHitAction::FooterAction, -1};
  }
  float cell_r = 0.0f, cell_l = 0.0f;
  int idx = hit_cell(x, y, cell_r, &cell_l);
  if (idx < 0) return {};
  bool has_grip = queue_mode_ && items_.size() > 1;
  float cov_l = cell_l + 8.0f;
  float cov_sz = 50.0f;
  if (x >= cov_l && x <= cov_l + cov_sz) return {ListHitAction::PlayCover, idx};
  if (x >= cell_r - 36.0f && x <= cell_r - 2.0f) return {ListHitAction::RowAction, idx};
  if (has_grip && x >= cell_r - 58.0f && x < cell_r - 36.0f) return {ListHitAction::DragHandle, idx};
  return {ListHitAction::PlayRow, idx};
}

bool VirtualList::ensure_resources(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite) {
  if (!dc || !dwrite) return false;
  if (cached_dc_ != dc || !brush_) {
    brush_.Reset();
    bmp_brush_.Reset();
    cached_dc_ = dc;
    if (FAILED(dc->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0), brush_.GetAddressOf())) || !brush_) {
      return false;
    }
  }
  return make_text_format(dwrite, DWRITE_FONT_WEIGHT_NORMAL, 14.5f, false, true, title_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 14.5f, false, true, title_active_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_NORMAL, 13.5f, true, false, empty_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_NORMAL, 12.5f, false, true, sub_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 11.0f, true, false, badge_fmt_);
}

void VirtualList::render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
                         ImageCache& img_cache, const ThemePalette& theme,
                         const std::string& active_key,
                         const std::vector<VIPStatus>* vips,
                         bool is_queue_mode,
                         bool show_badge,
                         const std::map<std::string, ProgressEntry>* progress,
                         bool is_playing,
                         const std::string& active_coll_key,
                         int active_index) {
  if (!dc || !dwrite) return;
  float view_w = bounds_.right - bounds_.left;
  float view_h = bounds_.bottom - bounds_.top;
  if (view_w <= 1.0f || view_h <= 1.0f) return;
  if (!ensure_resources(dc, dwrite)) return;

  auto* brush = brush_.Get();
  auto* title_fmt = title_fmt_.Get();
  auto* title_active_fmt = title_active_fmt_.Get();
  auto* sub_fmt = sub_fmt_.Get();
  auto* badge_fmt = badge_fmt_.Get();

  dc->PushAxisAlignedClip(bounds_, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);

  float rh = row_height();
  float card_top = bounds_.top + top_inset_ - scroll_y_;
  float content_top = bounds_.top + top_inset_ + 10.0f;
  float footer_h = (!items_.empty() && !footer_label_.empty()) ? 56.0f : 0.0f;
  float card_bot = bounds_.bottom;
  if (items_.empty()) {
    if (!loading_ || !error_msg_.empty()) {
      float empty_h = (!error_msg_.empty() || !empty_action_label_.empty()) ? 180.0f : 90.0f;
      card_bot = is_queue_mode ? std::max(card_top + empty_h, bounds_.bottom - bottom_inset_)
                               : std::min(bounds_.bottom, card_top + empty_h);
    } else {
      card_bot = std::max(card_top + 120.0f, bounds_.bottom - bottom_inset_);
    }
  } else {
    float min_bot = is_queue_mode ? std::max(card_top + 60.0f, bounds_.bottom - bottom_inset_) : (card_top + 60.0f);
    card_bot = std::max(min_bot, card_top + 10.0f + static_cast<float>(row_count()) * rh + footer_h + 10.0f);
  }

  // ShellListSurfaceContainer: 自然高度圆角卡片，随内容滚动
  D2D1_RECT_F surf_rc{bounds_.left + 0.5f, card_top + 0.5f, bounds_.right - 0.5f, card_bot - 0.5f};
  brush->SetColor(theme.card);
  dc->FillRoundedRectangle(D2D1::RoundedRect(surf_rc, 22.0f, 22.0f), brush);
  dc->PushAxisAlignedClip({bounds_.left + 2.0f, std::max(bounds_.top, card_top + 4.0f), bounds_.right - 2.0f, std::min(bounds_.bottom, card_bot - 4.0f)},
                          D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
  auto finish_card = [&](bool draw_sb) {
    dc->PopAxisAlignedClip();
    brush->SetColor(theme.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(surf_rc, 22.0f, 22.0f), brush, 1.0f);
    dc->PopAxisAlignedClip();
    if (draw_sb) {
      float sb_top = 0.0f, sb_track_h = 0.0f, thumb_y = 0.0f, thumb_h = 0.0f, mscroll = 0.0f;
      if (scrollbar_metrics(sb_top, sb_track_h, thumb_y, thumb_h, mscroll)) {
        float sb_alpha = 1.0f;
        if (!sb_dragging_ && !sb_hover_) {
          uint64_t age = (sb_active_ms_ > 0) ? (GetTickCount64() - sb_active_ms_) : 2000ULL;
          if (age >= 1300ULL) sb_alpha = 0.0f;
          else if (age > 900ULL) sb_alpha = 1.0f - static_cast<float>(age - 900ULL) / 400.0f;
        }
        if (sb_alpha > 0.01f) {
          float sb_w = (sb_dragging_ || sb_hover_) ? 6.5f : 4.5f;
          float sb_r = scrollbar_right();
          D2D1_RECT_F sb_rc = D2D1::RectF(sb_r - sb_w, thumb_y, sb_r, thumb_y + thumb_h);
          D2D1_COLOR_F sb_col = theme.text_secondary;
          sb_col.a *= (sb_dragging_ ? 0.68f : (sb_hover_ ? 0.50f : 0.34f)) * sb_alpha;
          brush->SetColor(sb_col);
          dc->FillRoundedRectangle(D2D1::RoundedRect(sb_rc, sb_w * 0.5f, sb_w * 0.5f), brush);
        }
      }
    }
  };

  if (items_.empty()) {
    empty_action_rc_ = {};
    if (loading_ && error_msg_.empty()) {
      int cols = col_count();
      float inner_l = bounds_.left + 12.0f, inner_r = bounds_.right - 14.0f;
      constexpr float kGap = 12.0f;
      float cell_w = (inner_r - inner_l - kGap * static_cast<float>(cols - 1)) / static_cast<float>(cols);
      float avail_h = std::max(0.0f, view_h - top_inset_ - bottom_inset_);
      int rows = std::clamp(static_cast<int>(avail_h / rh), 3, 10);
      float phase = static_cast<float>(GetTickCount64() % 1400ULL) / 1400.0f;
      float pulse = 0.5f - 0.5f * std::cos(phase * 6.2831853f);
      for (int r = 0; r < rows; ++r) {
        float y0 = card_top + 10.0f + static_cast<float>(r) * rh;
        for (int c = 0; c < cols; ++c) {
          float cell_l = inner_l + static_cast<float>(c) * (cell_w + kGap);
          float cell_r = cell_l + cell_w;
          float wave = 0.5f - 0.5f * std::cos((phase + static_cast<float>(r) * 0.08f + static_cast<float>(c) * 0.12f) * 6.2831853f);
          float a = (theme.is_dark ? 0.07f : 0.055f) + 0.055f * (0.65f * wave + 0.35f * pulse);
          D2D1_COLOR_F sk_col = D2D1::ColorF(theme.text_secondary.r, theme.text_secondary.g, theme.text_secondary.b, a);
          brush->SetColor(sk_col);
          D2D1_RECT_F cov_rc = D2D1::RectF(cell_l + 8.0f, y0 + 10.0f, cell_l + 58.0f, y0 + 60.0f);
          dc->FillRoundedRectangle(D2D1::RoundedRect(cov_rc, 13.0f, 13.0f), brush);
          float tl = cov_rc.right + 12.0f;
          float max_tw = std::max(40.0f, cell_r - 24.0f - tl);
          float w1 = std::min(max_tw, max_tw * (0.48f + 0.18f * static_cast<float>((r + c) % 3)));
          float w2 = std::min(max_tw, max_tw * (0.28f + 0.12f * static_cast<float>((r * 2 + c) % 3)));
          dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(tl, y0 + 17.0f, tl + w1, y0 + 31.0f), 5.0f, 5.0f), brush);
          dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(tl, y0 + 39.0f, tl + w2, y0 + 50.0f), 4.0f, 4.0f), brush);
        }
      }
      finish_card(false);
      return;
    }
    std::wstring empty_w = error_msg_.empty() ? (empty_msg_.empty() ? tr(L"暂无曲目", L"No tracks") : empty_msg_) : utf8_to_wide(error_msg_);
    if (!error_msg_.empty()) {
      float cx = (bounds_.left + bounds_.right) * 0.5f;
      float cy = (card_top + card_bot) * 0.5f;
      brush->SetColor(theme.danger);
      icons_.draw(dc, brush, D2D1::RectF(cx - 18.0f, cy - 72.0f, cx + 18.0f, cy - 36.0f), IconKind::Alert, 30.0f, 1.85f);
      brush->SetColor(theme.text_secondary);
      dc->DrawText(empty_w.c_str(), static_cast<UINT32>(empty_w.size()), empty_fmt_.Get(),
                   D2D1::RectF(bounds_.left + 24.0f, cy - 28.0f, bounds_.right - 24.0f, cy + 18.0f), brush);
      empty_action_rc_ = D2D1::RectF(cx - 60.0f, cy + 24.0f, cx + 60.0f, cy + 60.0f);
      brush->SetColor(theme.accent);
      dc->FillRoundedRectangle(D2D1::RoundedRect(empty_action_rc_, 18.0f, 18.0f), brush);
      brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f));
      const wchar_t* retry_txt = tr(L"重试", L"Retry");
      dc->DrawText(retry_txt, static_cast<UINT32>(wcslen(retry_txt)), empty_fmt_.Get(), empty_action_rc_, brush);
    } else if (!empty_action_label_.empty()) {
      float cx = (bounds_.left + bounds_.right) * 0.5f;
      float cy = (card_top + card_bot) * 0.5f;
      brush->SetColor(theme.text_secondary);
      dc->DrawText(empty_w.c_str(), static_cast<UINT32>(empty_w.size()), empty_fmt_.Get(),
                   D2D1::RectF(bounds_.left, cy - 42.0f, bounds_.right, cy - 10.0f), brush);
      empty_action_rc_ = D2D1::RectF(cx - 68.0f, cy + 4.0f, cx + 68.0f, cy + 40.0f);
      brush->SetColor(theme.accent);
      dc->FillRoundedRectangle(D2D1::RoundedRect(empty_action_rc_, 18.0f, 18.0f), brush);
      brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f));
      dc->DrawText(empty_action_label_.c_str(), static_cast<UINT32>(empty_action_label_.size()),
                   empty_fmt_.Get(), empty_action_rc_, brush);
    } else {
      brush->SetColor(theme.text_secondary);
      dc->DrawText(empty_w.c_str(), static_cast<UINT32>(empty_w.size()), empty_fmt_.Get(),
                   D2D1::RectF(bounds_.left + 24.0f, card_top, bounds_.right - 24.0f, card_bot), brush);
    }
    finish_card(false);
    return;
  }

  int cols = col_count();
  float inner_l = bounds_.left + 12.0f, inner_r = bounds_.right - (is_queue_mode ? 16.0f : 14.0f);
  constexpr float kGap = 12.0f;
  float cell_w = (inner_r - inner_l - kGap * static_cast<float>(cols - 1)) / static_cast<float>(cols);
  float eff_sy = std::max(0.0f, scroll_y_ - top_inset_);
  int first = std::max(0, static_cast<int>(std::floor(eff_sy / rh))) * cols;
  int last = std::min(static_cast<int>(items_.size()) - 1,
                      (static_cast<int>(std::ceil((eff_sy + view_h) / rh)) + 1) * cols - 1);
  float row_r = 16.0f;
  float cov_sz = 50.0f;
  float cov_r = 13.0f;
  bool has_grip = is_queue_mode && items_.size() > 1;

  for (int i = first; i <= last; ++i) {
    const auto& t = items_[static_cast<size_t>(i)];
    int row = i / cols, col = i % cols;
    float y0 = content_top + static_cast<float>(row) * rh - scroll_y_;
    float cell_l = inner_l + static_cast<float>(col) * (cell_w + kGap);
    float cell_r = cell_l + cell_w;
    D2D1_RECT_F row_rc = D2D1::RectF(cell_l, y0 + 2.0f, cell_r, y0 + rh - 2.0f);
    bool is_coll = (t.kind == "podcast_feed" || t.kind == "playlist");
    std::string coll_key = (t.kind == "podcast_feed") ? t.url : (t.kind == "playlist" ? (t.source + ":" + t.rid) : std::string());
    std::string row_key = is_coll ? std::string() : t.canonical_key();
    bool is_active = is_coll ? (!active_coll_key.empty() && coll_key == active_coll_key)
                             : (is_queue_mode ? (active_index >= 0 && i == active_index)
                                              : (!active_key.empty() && row_key == active_key));
    bool is_hover = (i == hover_idx_);
    bool is_dragged = is_queue_mode && (i == drag_from_idx_);

    if (is_dragged) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, row_r, row_r), brush);
      brush->SetColor(theme.accent);
      dc->DrawRoundedRectangle(D2D1::RoundedRect(row_rc, row_r, row_r), brush, 1.4f);
    } else if (is_active) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, row_r, row_r), brush);
    } else if (is_hover) {
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, row_r, row_r), brush);
    }

    // 封面占位或位图（合集行顶部叠层卡边：不透明预混色 + 行底色镂空缝隙，零重叠色阶）
    float cov_off = 8.0f;
    float cov_y = y0 + (rh - cov_sz) * 0.5f;
    D2D1_RECT_F cover_rc = D2D1::RectF(row_rc.left + cov_off, cov_y,
                                       row_rc.left + cov_off + cov_sz, cov_y + cov_sz);
    if (is_coll) {
      auto blend = [](D2D1_COLOR_F b, D2D1_COLOR_F f, float a) {
        return D2D1::ColorF(b.r * (1.0f - a) + f.r * a, b.g * (1.0f - a) + f.g * a,
                            b.b * (1.0f - a) + f.b * a, 1.0f);
      };
      D2D1_COLOR_F row_bg = is_active ? blend(theme.card, theme.accent_soft, theme.accent_soft.a)
                                      : (is_hover ? theme.surface_hover : theme.card);
      brush->SetColor(blend(row_bg, theme.text_secondary, 0.20f));
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(cover_rc.left + 8.0f, cover_rc.top - 6.5f, cover_rc.right - 8.0f, cover_rc.top + 8.0f), 6.0f, 6.0f), brush);
      brush->SetColor(row_bg);
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(cover_rc.left + 8.0f, cover_rc.top - 4.8f, cover_rc.right - 8.0f, cover_rc.top + 9.5f), 6.0f, 6.0f), brush);
      brush->SetColor(blend(row_bg, theme.text_secondary, 0.36f));
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(cover_rc.left + 4.0f, cover_rc.top - 3.8f, cover_rc.right - 4.0f, cover_rc.top + 10.5f), 7.0f, 7.0f), brush);
      brush->SetColor(row_bg);
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(cover_rc.left + 4.0f, cover_rc.top - 1.6f, cover_rc.right - 4.0f, cover_rc.top + 12.5f), 7.0f, 7.0f), brush);
    }
    std::string pic_key = !t.pic.empty() ? t.pic : ((t.kind == "library" && t.has_cover) ? t.rid : std::string());
    ID2D1Bitmap* bmp = img_cache.get_or_request(pic_key, t.kind == "library");
    if (bmp) {
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(cover_rc, cov_r, cov_r), brush);
      if (!bmp_brush_) {
        dc->CreateBitmapBrush(bmp, bmp_brush_.GetAddressOf());
      } else {
        bmp_brush_->SetBitmap(bmp);
      }
      if (bmp_brush_) {
        auto bsz = bmp->GetSize();
        if (bsz.width > 0.0f && bsz.height > 0.0f) {
          bmp_brush_->SetTransform(
              D2D1::Matrix3x2F::Scale((cover_rc.right - cover_rc.left) / bsz.width,
                                      (cover_rc.bottom - cover_rc.top) / bsz.height) *
              D2D1::Matrix3x2F::Translation(cover_rc.left, cover_rc.top));
          dc->FillRoundedRectangle(D2D1::RoundedRect(cover_rc, cov_r, cov_r), bmp_brush_.Get());
        }
      } else {
        dc->DrawBitmap(bmp, cover_rc);
      }
    } else {
      draw_cover_placeholder(dc, brush, icons_, cover_rc, cov_r, t.kind, theme);
    }
    bool is_loading_coll = is_coll && !loading_feed_url_.empty() && coll_key == loading_feed_url_;
    if (is_loading_coll) {
      brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.44f));
      dc->FillRoundedRectangle(D2D1::RoundedRect(cover_rc, cov_r, cov_r), brush);
      D2D1_POINT_2F c{(cover_rc.left + cover_rc.right) * 0.5f, (cover_rc.top + cover_rc.bottom) * 0.5f};
      brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.35f));
      dc->DrawEllipse(D2D1::Ellipse(c, 8.0f, 8.0f), brush, 2.0f);
      D2D1_MATRIX_3X2_F prev;
      dc->GetTransform(&prev);
      float deg = static_cast<float>((GetTickCount64() % 700ULL) * 360ULL) / 700.0f;
      dc->SetTransform(D2D1::Matrix3x2F::Rotation(deg, c) * prev);
      brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.95f));
      dc->DrawLine(D2D1::Point2F(c.x, c.y - 8.0f), D2D1::Point2F(c.x + 5.5f, c.y - 5.5f), brush, 2.2f);
      dc->SetTransform(prev);
    } else if (is_hover || is_active) {
      brush->SetColor(D2D1::ColorF(0.0f, 0.0f, 0.0f, is_hover ? 0.42f : 0.34f));
      dc->FillRoundedRectangle(D2D1::RoundedRect(cover_rc, cov_r, cov_r), brush);
      brush->SetColor(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.96f));
      if (!is_hover && is_active && is_playing) {
        float cx = (cover_rc.left + cover_rc.right) * 0.5f;
        float cy = (cover_rc.top + cover_rc.bottom) * 0.5f;
        float bw = 3.0f;
        float gap = 2.8f;
        float hs[3] = {9.0f, 16.0f, 12.0f};
        for (int b = -1; b <= 1; ++b) {
          float bx = cx + static_cast<float>(b) * (bw + gap) - bw * 0.5f;
          float bh = hs[b + 1];
          dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(bx, cy - bh * 0.5f, bx + bw, cy + bh * 0.5f), bw * 0.5f, bw * 0.5f), brush);
        }
      } else {
        IconKind cov_ico = (is_hover && is_active && is_playing) ? IconKind::Pause : IconKind::Play;
        icons_.draw(dc, brush, cover_rc, cov_ico, 17.0f);
      }
    }
    brush->SetColor(is_active ? theme.accent : theme.border);
    dc->DrawRoundedRectangle(D2D1::RoundedRect(cover_rc, cov_r, cov_r), brush, is_active ? 1.25f : 0.75f);

    // 标题与副标题（按行懒缓存 UTF-16 宽串，避免惯性滚动每帧重复转换）
    if (text_cache_.size() != items_.size()) text_cache_.resize(items_.size());
    auto& tc = text_cache_[static_cast<size_t>(i)];
    if (!tc.ready) {
      tc.title = utf8_to_wide(t.title);
      tc.sub = utf8_to_wide(t.subtitle());
      if (!t.vip_tag.empty()) tc.vip = utf8_to_wide(t.vip_tag);
      tc.ready = true;
    }
    // 来源徽标与 VIP 标签从右向左紧贴操作区排布（队列模式右侧预留 ≡ 排序手柄槽位）
    float mid_y = y0 + rh * 0.5f;
    float right_x = has_grip ? (cell_r - 60.0f) : (cell_r - 38.0f);
    if (show_badge && t.kind != "playlist") {
      if (tc.badge.empty()) {
        tc.badge = (t.kind == "podcast_feed") ? tr(L"订阅", L"Show") : utf8_to_wide(t.source_badge());
        tc.badge_w = 0.0f;
      }
      if (!tc.badge.empty()) {
        if (tc.badge_w <= 0.0f) {
          float bw = 52.0f;
          Microsoft::WRL::ComPtr<IDWriteTextLayout> blay;
          if (SUCCEEDED(dwrite->CreateTextLayout(tc.badge.c_str(), static_cast<UINT32>(tc.badge.size()), badge_fmt, 200.0f, 20.0f, &blay)) && blay) {
            DWRITE_TEXT_METRICS bm{};
            if (SUCCEEDED(blay->GetMetrics(&bm))) bw = (std::min)(96.0f, (std::max)(34.0f, bm.width + 14.0f));
          }
          tc.badge_w = bw;
        }
        D2D1_RECT_F badge_rc = D2D1::RectF(right_x - tc.badge_w, mid_y - 10.0f, right_x, mid_y + 10.0f);
        brush->SetColor(theme.surface_hover);
        dc->FillRoundedRectangle(D2D1::RoundedRect(badge_rc, 7.0f, 7.0f), brush);
        brush->SetColor(theme.text_secondary);
        dc->DrawText(tc.badge.c_str(), static_cast<UINT32>(tc.badge.size()), badge_fmt, badge_rc, brush);
        right_x -= (tc.badge_w + 6.0f);
      }
    }
    if (!t.vip_tag.empty()) {
      bool unlocked = t.vip_playable;
      if (vips && !t.source.empty()) {
        for (const auto& vs : *vips) {
          if (vs.platform == t.source) {
            unlocked = vs.logged_in && vs.token_state != "invalid" && (t.vip_playable || t.vip_tag == "VIP");
            break;
          }
        }
      }
      float vw = (tc.vip.size() <= 3) ? 38.0f : 52.0f;
      D2D1_RECT_F vip_rc = D2D1::RectF(right_x - vw, mid_y - 10.0f, right_x, mid_y + 10.0f);
      brush->SetColor(unlocked ? rgba(0xF59E0B, 0.16f) : theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(vip_rc, 7.0f, 7.0f), brush);
      brush->SetColor(unlocked ? rgba(0xD97706) : theme.text_secondary);
      dc->DrawText(tc.vip.c_str(), static_cast<UINT32>(tc.vip.size()), badge_fmt, vip_rc, brush);
      right_x -= (vw + 6.0f);
    }

    float text_left = cover_rc.right + 12.0f;
    float text_right = std::max(text_left, right_x - 4.0f);
    brush->SetColor(is_active ? theme.accent : theme.text_primary);
    dc->DrawText(tc.title.c_str(), static_cast<UINT32>(tc.title.size()),
                 is_active ? title_active_fmt : title_fmt,
                 D2D1::RectF(text_left, mid_y - 22.0f, text_right, mid_y + 1.0f), brush);

    std::wstring status_badge;
    bool status_is_accent = false;
    if (!is_coll && progress) {
      auto pit = progress->find(row_key);
      if (pit != progress->end()) {
        if (pit->second.played && t.kind == "podcast") {
          status_badge = tr(L" · 已听", L" · Played");
        } else if (!pit->second.played && pit->second.position > 5.0) {
          int total_s = static_cast<int>(pit->second.position);
          int h = total_s / 3600;
          int m = (total_s % 3600) / 60;
          int s = total_s % 60;
          wchar_t buf[32]{};
          if (h > 0) swprintf_s(buf, L"%d:%02d:%02d", h, m, s);
          else swprintf_s(buf, L"%d:%02d", m, s);
          status_badge = std::wstring(tr(L" · 续播 ", L" · Resume ")) + buf;
          status_is_accent = true;
        }
      }
    }

    if (!status_badge.empty() && text_right > text_left + 20.0f) {
      float badge_w = 0.0f;
      Microsoft::WRL::ComPtr<IDWriteTextLayout> blay;
      if (SUCCEEDED(dwrite->CreateTextLayout(status_badge.c_str(), static_cast<UINT32>(status_badge.size()),
                                             sub_fmt, 200.0f, 20.0f, blay.GetAddressOf())) && blay) {
        DWRITE_TEXT_METRICS bm{};
        if (SUCCEEDED(blay->GetMetrics(&bm))) badge_w = std::ceil(bm.widthIncludingTrailingWhitespace) + 2.0f;
      }
      float sub_max_w = std::max(0.0f, (text_right - text_left) - badge_w);
      float used_sub_w = 0.0f;
      if (sub_max_w > 4.0f && !tc.sub.empty()) {
        Microsoft::WRL::ComPtr<IDWriteTextLayout> slay;
        if (SUCCEEDED(dwrite->CreateTextLayout(tc.sub.c_str(), static_cast<UINT32>(tc.sub.size()),
                                               sub_fmt, sub_max_w, 20.0f, slay.GetAddressOf())) && slay) {
          DWRITE_TEXT_METRICS sm{};
          if (SUCCEEDED(slay->GetMetrics(&sm))) used_sub_w = std::min(sub_max_w, std::ceil(sm.widthIncludingTrailingWhitespace));
          brush->SetColor(theme.text_secondary);
          dc->DrawTextLayout(D2D1::Point2F(text_left, mid_y + 2.0f), slay.Get(), brush, D2D1_DRAW_TEXT_OPTIONS_CLIP);
        }
      }
      brush->SetColor(status_is_accent ? theme.accent : theme.text_secondary);
      if (blay) {
        blay->SetMaxWidth(std::max(0.0f, text_right - (text_left + used_sub_w)));
        dc->DrawTextLayout(D2D1::Point2F(text_left + used_sub_w, mid_y + 2.0f), blay.Get(), brush, D2D1_DRAW_TEXT_OPTIONS_CLIP);
      } else {
        dc->DrawText(status_badge.c_str(), static_cast<UINT32>(status_badge.size()), sub_fmt,
                     D2D1::RectF(text_left + used_sub_w, mid_y + 2.0f, text_right, mid_y + 22.0f), brush);
      }
    } else {
      brush->SetColor(theme.text_secondary);
      dc->DrawText(tc.sub.c_str(), static_cast<UINT32>(tc.sub.size()), sub_fmt,
                   D2D1::RectF(text_left, mid_y + 2.0f, text_right, mid_y + 22.0f), brush);
    }

    if (has_grip && (is_hover || is_dragged)) {
      float gx = cell_r - 47.0f;
      D2D1_COLOR_F gc = is_dragged ? theme.accent : theme.text_secondary;
      if (!is_dragged) gc.a *= 0.92f;
      brush->SetColor(gc);
      for (float dx : {-2.0f, 2.0f})
        for (float dy : {-4.0f, 0.0f, 4.0f})
          dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(gx + dx, mid_y + dy), 1.15f, 1.15f), brush);
    }
    D2D1_RECT_F q_rc = D2D1::RectF(cell_r - 36.0f, mid_y - 17.0f,
                                   cell_r - 2.0f, mid_y + 17.0f);
    float mx = (q_rc.left + q_rc.right) * 0.5f, my = (q_rc.top + q_rc.bottom) * 0.5f;
    if (is_hover && hover_action_) {
      brush->SetColor(theme.border);
      dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(mx, my), 17.0f, 17.0f), brush);
    }
    D2D1_COLOR_F act_col = (is_hover && hover_action_) ? theme.text_primary : theme.text_secondary;
    if (!is_hover) act_col.a *= 0.45f;
    brush->SetColor(act_col);
    for (float dx : {-5.0f, 0.0f, 5.0f}) dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(mx + dx, my), 1.5f, 1.5f), brush);
  }
  if (bmp_brush_) bmp_brush_->SetBitmap(nullptr);

  if (is_queue_mode && drag_from_idx_ >= 0 && drag_target_idx_ >= 0 &&
      drag_target_idx_ != drag_from_idx_ && drag_target_idx_ != drag_from_idx_ + 1) {
    float line_y = content_top + static_cast<float>(drag_target_idx_) * rh - scroll_y_;
    if (line_y >= bounds_.top - 2.0f && line_y <= bounds_.bottom + 2.0f) {
      brush->SetColor(theme.accent);
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(inner_l + 12.0f, line_y - 1.25f, inner_r - 12.0f, line_y + 1.25f), 1.25f, 1.25f), brush);
    }
  }

  footer_rc_ = {};
  if (!footer_label_.empty()) {
    float fy = content_top + static_cast<float>(row_count()) * rh - scroll_y_ + 10.0f;
    if (fy < bounds_.bottom && fy + 36.0f > bounds_.top) {
      if (footer_label_ != cached_footer_label_) {
        cached_footer_label_ = footer_label_;
        cached_footer_w_ = 128.0f;
        if (dwrite && empty_fmt_) {
          Microsoft::WRL::ComPtr<IDWriteTextLayout> tl;
          if (SUCCEEDED(dwrite->CreateTextLayout(footer_label_.c_str(), static_cast<UINT32>(footer_label_.size()),
                                                 empty_fmt_.Get(), 1000.0f, 36.0f, tl.GetAddressOf()))) {
            DWRITE_TEXT_METRICS tm{};
            if (SUCCEEDED(tl->GetMetrics(&tm))) {
              cached_footer_w_ = std::clamp(tm.widthIncludingTrailingWhitespace + 44.0f, 128.0f, 320.0f);
            }
          }
        }
      }
      float fw = cached_footer_w_;
      float cx = (bounds_.left + bounds_.right) * 0.5f;
      footer_rc_ = D2D1::RectF(cx - fw * 0.5f, fy, cx + fw * 0.5f, fy + 36.0f);
      D2D1_COLOR_F bg = theme.surface;
      if (footer_loading_) bg.a *= 0.38f;
      brush->SetColor(bg);
      dc->FillRoundedRectangle(D2D1::RoundedRect(footer_rc_, 18.0f, 18.0f), brush);
      brush->SetColor(theme.border);
      dc->DrawRoundedRectangle(D2D1::RoundedRect(footer_rc_, 18.0f, 18.0f), brush, 1.0f);
      D2D1_COLOR_F fg = theme.text_primary;
      if (footer_loading_) fg.a *= 0.38f;
      brush->SetColor(fg);
      dc->DrawText(footer_label_.c_str(), static_cast<UINT32>(footer_label_.size()), empty_fmt_.Get(), footer_rc_, brush);
    }
  }

  finish_card(true);
}

}  // namespace muziko
