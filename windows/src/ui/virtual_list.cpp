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
  }
  hover_idx_ = -1;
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

int VirtualList::col_count() const {
  float w = bounds_.right - bounds_.left;
  return w >= 1340.0f ? 3 : (w >= 780.0f ? 2 : 1);
}

int VirtualList::row_count() const {
  int cols = col_count();
  return (static_cast<int>(items_.size()) + cols - 1) / cols;
}

int VirtualList::hit_cell(float x, float y, float& cell_r) const {
  int cols = col_count();
  float inner_l = bounds_.left + 8.0f, inner_r = bounds_.right - 14.0f;
  constexpr float kGap = 12.0f;
  float cell_w = (inner_r - inner_l - kGap * static_cast<float>(cols - 1)) / static_cast<float>(cols);
  if (cell_w <= 1.0f || x < inner_l || x > inner_r) return -1;
  int row = static_cast<int>((y - bounds_.top + scroll_y_) / kRowHeight);
  int col = std::clamp(static_cast<int>((x - inner_l) / (cell_w + kGap)), 0, cols - 1);
  float cell_l = inner_l + static_cast<float>(col) * (cell_w + kGap);
  cell_r = cell_l + cell_w;
  if (x < cell_l || x > cell_r) return -1;
  int idx = row * cols + col;
  return (idx >= 0 && idx < static_cast<int>(items_.size())) ? idx : -1;
}

float VirtualList::max_scroll() const {
  float view_h = std::max(0.0f, bounds_.bottom - bounds_.top);
  float total_h = static_cast<float>(row_count()) * kRowHeight;
  return std::max(0.0f, total_h - view_h);
}

void VirtualList::clamp_scroll() {
  scroll_y_ = std::clamp(scroll_y_, 0.0f, max_scroll());
}

void VirtualList::on_wheel(float delta_y) {
  // delta_y > 0 表示向上滚，内容向下移（scroll_y 减小）
  velocity_y_ -= delta_y * 0.42f;
  velocity_y_ = std::clamp(velocity_y_, -65.0f, 65.0f);
}

bool VirtualList::step_inertia() {
  if (std::fabs(velocity_y_) < 0.15f) {
    velocity_y_ = 0.0f;
    return false;
  }
  float prev = scroll_y_;
  scroll_y_ += velocity_y_;
  clamp_scroll();
  if (scroll_y_ == prev) {
    velocity_y_ = 0.0f;
    return false;
  }
  velocity_y_ *= 0.88f;
  return true;
}

void VirtualList::scroll_to_index(int idx) {
  if (idx < 0 || idx >= static_cast<int>(items_.size())) return;
  float y = static_cast<float>(idx / col_count()) * kRowHeight;
  float view_h = bounds_.bottom - bounds_.top;
  if (y < scroll_y_) scroll_y_ = y;
  else if (y + kRowHeight > scroll_y_ + view_h) scroll_y_ = y + kRowHeight - view_h;
  velocity_y_ = 0.0f;
  clamp_scroll();
}

bool VirtualList::is_near_bottom(float threshold_px) const {
  float mscroll = max_scroll();
  if (mscroll <= 0.0f) return false;
  return (mscroll - scroll_y_) <= threshold_px;
}

bool VirtualList::on_mouse_move(float x, float y) {
  int prev_idx = hover_idx_;
  bool prev_fav = hover_fav_;
  bool prev_more = hover_more_;
  if (x < bounds_.left || x > bounds_.right || y < bounds_.top || y > bounds_.bottom) {
    hover_idx_ = -1;
    hover_fav_ = false;
    hover_more_ = false;
    return prev_idx != hover_idx_ || prev_fav != hover_fav_ || prev_more != hover_more_;
  }
  float cell_r = 0.0f;
  int idx = hit_cell(x, y, cell_r);
  if (idx < 0) {
    hover_idx_ = -1;
    hover_fav_ = false;
    hover_more_ = false;
    return prev_idx != hover_idx_ || prev_fav != hover_fav_ || prev_more != hover_more_;
  }
  hover_idx_ = idx;
  hover_more_ = x >= cell_r - 34.0f && x <= cell_r - 2.0f;
  hover_fav_ = x >= cell_r - 70.0f && x < cell_r - 34.0f;
  return prev_idx != hover_idx_ || prev_fav != hover_fav_ || prev_more != hover_more_;
}

bool VirtualList::on_mouse_leave() {
  bool changed = (hover_idx_ != -1 || hover_fav_ || hover_more_);
  hover_idx_ = -1;
  hover_fav_ = false;
  hover_more_ = false;
  return changed;
}

ListHitResult VirtualList::hit_test(float x, float y) const {
  if (x < bounds_.left || x > bounds_.right || y < bounds_.top || y > bounds_.bottom) {
    return {};
  }
  if (items_.empty()) {
    if (error_msg_.empty() && !empty_action_label_.empty() &&
        x >= empty_action_rc_.left && x <= empty_action_rc_.right &&
        y >= empty_action_rc_.top && y <= empty_action_rc_.bottom) {
      return {ListHitAction::EmptyAction, -1};
    }
    return {};
  }
  float cell_r = 0.0f;
  int idx = hit_cell(x, y, cell_r);
  if (idx < 0) return {};
  if (x >= cell_r - 34.0f && x <= cell_r - 2.0f) return {ListHitAction::MoreAction, idx};
  if (x >= cell_r - 70.0f && x < cell_r - 34.0f) return {ListHitAction::ToggleFav, idx};
  return {ListHitAction::PlayRow, idx};
}

bool VirtualList::ensure_resources(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite) {
  if (!dc || !dwrite) return false;
  if (cached_dc_ != dc || !brush_) {
    brush_.Reset();
    cached_dc_ = dc;
    if (FAILED(dc->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0), brush_.GetAddressOf())) || !brush_) {
      return false;
    }
  }
  return make_text_format(dwrite, DWRITE_FONT_WEIGHT_SEMI_BOLD, 13.5f, false, true, title_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_SEMI_BOLD, 13.5f, true, false, empty_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_NORMAL, 11.5f, false, true, sub_fmt_) &&
         make_text_format(dwrite, DWRITE_FONT_WEIGHT_MEDIUM, 10.5f, true, false, badge_fmt_);
}

void VirtualList::render(ID2D1DeviceContext* dc, IDWriteFactory1* dwrite,
                         ImageCache& img_cache, const ThemePalette& theme,
                         const UserStore& personal, const std::string& active_key,
                         const std::vector<VIPStatus>* vips) {
  if (!dc || !dwrite) return;
  float view_w = bounds_.right - bounds_.left;
  float view_h = bounds_.bottom - bounds_.top;
  if (view_w <= 1.0f || view_h <= 1.0f) return;
  if (!ensure_resources(dc, dwrite)) return;

  auto* brush = brush_.Get();
  auto* title_fmt = title_fmt_.Get();
  auto* sub_fmt = sub_fmt_.Get();
  auto* badge_fmt = badge_fmt_.Get();

  dc->PushAxisAlignedClip(bounds_, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);

  if (items_.empty()) {
    empty_action_rc_ = {};
    std::wstring empty_w = error_msg_.empty() ? (empty_msg_.empty() ? L"暂无曲目" : empty_msg_) : utf8_to_wide(error_msg_);
    if (error_msg_.empty() && !empty_action_label_.empty()) {
      float cx = (bounds_.left + bounds_.right) * 0.5f;
      float cy = (bounds_.top + bounds_.bottom) * 0.5f;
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
                   bounds_, brush);
    }
    dc->PopAxisAlignedClip();
    return;
  }

  int cols = col_count();
  float inner_l = bounds_.left + 8.0f, inner_r = bounds_.right - 14.0f;
  constexpr float kGap = 12.0f;
  float cell_w = (inner_r - inner_l - kGap * static_cast<float>(cols - 1)) / static_cast<float>(cols);
  int first = std::max(0, static_cast<int>(std::floor(scroll_y_ / kRowHeight))) * cols;
  int last = std::min(static_cast<int>(items_.size()) - 1,
                      (static_cast<int>(std::ceil((scroll_y_ + view_h) / kRowHeight)) + 1) * cols - 1);

  for (int i = first; i <= last; ++i) {
    const auto& t = items_[static_cast<size_t>(i)];
    int row = i / cols, col = i % cols;
    float y0 = bounds_.top + static_cast<float>(row) * kRowHeight - scroll_y_;
    float cell_l = inner_l + static_cast<float>(col) * (cell_w + kGap);
    float cell_r = cell_l + cell_w;
    D2D1_RECT_F row_rc = D2D1::RectF(cell_l, y0 + 2.0f, cell_r, y0 + kRowHeight - 2.0f);
    bool is_active = !active_key.empty() && t.canonical_key() == active_key;
    bool is_hover = (i == hover_idx_);

    if (is_active) {
      brush->SetColor(theme.accent_soft);
      dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, 8.0f, 8.0f), brush);
    } else if (is_hover) {
      brush->SetColor(theme.surface_hover);
      dc->FillRoundedRectangle(D2D1::RoundedRect(row_rc, 8.0f, 8.0f), brush);
    }

    // 封面占位或位图
    D2D1_RECT_F cover_rc = D2D1::RectF(row_rc.left + 10.0f, y0 + 9.0f,
                                       row_rc.left + 50.0f, y0 + 49.0f);
    std::string pic_key = !t.pic.empty() ? t.pic : ((t.kind == "library" && t.has_cover) ? t.rid : std::string());
    ID2D1Bitmap* bmp = img_cache.get_or_request(pic_key, t.kind == "library");
    if (bmp) {
      dc->DrawBitmap(bmp, cover_rc);
    } else {
      draw_cover_placeholder(dc, brush, cover_rc, 6.0f, t.kind, theme);
    }

    // 标题与副标题（按行懒缓存 UTF-16 宽串，避免惯性滚动每帧重复转换）
    if (text_cache_.size() != items_.size()) text_cache_.resize(items_.size());
    auto& tc = text_cache_[static_cast<size_t>(i)];
    if (!tc.ready) {
      tc.title = utf8_to_wide(t.title);
      tc.sub = utf8_to_wide(t.subtitle());
      tc.badge = utf8_to_wide(t.source_badge());
      if (!t.vip_tag.empty()) tc.vip = utf8_to_wide(t.vip_tag);
      tc.ready = true;
    }
    float text_left = cover_rc.right + 12.0f;
    float text_right = std::max(text_left, cell_r - (t.vip_tag.empty() ? 151.0f : 204.0f));
    brush->SetColor(is_active ? theme.accent : theme.text_primary);
    dc->DrawText(tc.title.c_str(), static_cast<UINT32>(tc.title.size()), title_fmt,
                 D2D1::RectF(text_left, y0 + 9.0f, text_right, y0 + 30.0f), brush);

    brush->SetColor(theme.text_secondary);
    dc->DrawText(tc.sub.c_str(), static_cast<UINT32>(tc.sub.size()), sub_fmt,
                 D2D1::RectF(text_left, y0 + 31.0f, text_right, y0 + 50.0f), brush);

    // 来源徽标与 VIP 标签（动态结合当前 VIP 登录态）
    if (!t.vip_tag.empty()) {
      bool unlocked = t.vip_playable;
      if (!unlocked && vips && !t.source.empty()) {
        for (const auto& vs : *vips) {
          if (vs.platform == t.source && vs.logged_in && vs.token_state != "invalid") {
            unlocked = true;
            break;
          }
        }
      }
      D2D1_RECT_F vip_rc = D2D1::RectF(cell_r - 196.0f, y0 + 18.0f,
                                       cell_r - 144.0f, y0 + 38.0f);
      D2D1_COLOR_F vip_bg = unlocked ? rgba(0xF59E0B, 0.16f) : theme.surface_hover;
      D2D1_COLOR_F vip_fg = unlocked ? rgba(0xD97706) : theme.text_secondary;
      brush->SetColor(vip_bg);
      dc->FillRoundedRectangle(D2D1::RoundedRect(vip_rc, 5.0f, 5.0f), brush);
      static const std::wstring kUnlockedLabel = L"已解锁";
      const std::wstring& wvip = unlocked ? kUnlockedLabel : tc.vip;
      brush->SetColor(vip_fg);
      dc->DrawText(wvip.c_str(), static_cast<UINT32>(wvip.size()), badge_fmt,
                   vip_rc, brush);
    }

    D2D1_RECT_F badge_rc = D2D1::RectF(cell_r - 138.0f, y0 + 18.0f,
                                       cell_r - 86.0f, y0 + 38.0f);
    brush->SetColor(theme.surface_hover);
    dc->FillRoundedRectangle(D2D1::RoundedRect(badge_rc, 5.0f, 5.0f), brush);
    brush->SetColor(theme.text_secondary);
    dc->DrawText(tc.badge.c_str(), static_cast<UINT32>(tc.badge.size()), badge_fmt,
                 badge_rc, brush);

    // 收藏按钮与更多按钮
    bool fav = (t.kind == "radio")
                   ? personal.is_radio_subscribed(t.canonical_key(), t.url)
                   : (t.kind == "podcast_feed"
                          ? personal.is_podcast_subscribed(t.url)
                          : personal.is_favorite(t.canonical_key()));
    D2D1_RECT_F fav_rc = D2D1::RectF(cell_r - 70.0f, y0 + 14.0f,
                                     cell_r - 34.0f, y0 + 44.0f);
    brush->SetColor(fav ? theme.danger : (is_hover && hover_fav_ ? theme.text_primary : theme.text_secondary));
    const wchar_t* fav_txt = fav ? L"♥" : L"♡";
    dc->DrawText(fav_txt, 1, badge_fmt, fav_rc, brush);

    D2D1_RECT_F more_rc = D2D1::RectF(cell_r - 34.0f, y0 + 14.0f,
                                      cell_r - 2.0f, y0 + 44.0f);
    if (is_active) {
      // 对标 Web SVG_PLAYING 三根圆角竖柱频谱
      brush->SetColor(theme.accent);
      float bx = cell_r - 23.0f, by = y0 + 36.0f;
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(bx, by - 7.0f, bx + 3.0f, by), 1.2f, 1.2f), brush);
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(bx + 5.0f, by - 12.0f, bx + 8.0f, by), 1.2f, 1.2f), brush);
      dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(bx + 10.0f, by - 9.0f, bx + 13.0f, by), 1.2f, 1.2f), brush);
    } else {
      brush->SetColor(is_hover && hover_more_ ? theme.text_primary : theme.text_secondary);
      const wchar_t* more_txt = L"···";
      dc->DrawText(more_txt, 3, badge_fmt, more_rc, brush);
    }
  }

  // 极简滚动条指示
  float mscroll = max_scroll();
  if (mscroll > 1.0f) {
    float ratio = view_h / (static_cast<float>(row_count()) * kRowHeight);
    float thumb_h = std::max(28.0f, view_h * ratio);
    float thumb_y = bounds_.top + (scroll_y_ / mscroll) * (view_h - thumb_h);
    D2D1_RECT_F sb_rc = D2D1::RectF(bounds_.right - 6.0f, thumb_y,
                                    bounds_.right - 2.0f, thumb_y + thumb_h);
    brush->SetColor(theme.border);
    dc->FillRoundedRectangle(D2D1::RoundedRect(sb_rc, 2.0f, 2.0f), brush);
  }

  dc->PopAxisAlignedClip();
}

}  // namespace muziko
