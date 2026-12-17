#pragma once

#include <d2d1_1.h>
#include <wrl/client.h>

#include <array>
#include <initializer_list>

namespace muziko {

enum class IconKind : size_t {
  Play = 0,
  Pause,
  Prev,
  Next,
  Heart,
  HeartFill,
  Repeat,
  Repeat1,
  Shuffle,
  Order,
  Sleep,
  Lyric,
  Queue,
  Vol,
  VolMute,
  Plus,
  Close,
  Music,
  Podcast,
  Radio,
  Alert,
  Globe,
  Search,
  Menu,
  Back,
  ChevronDown,
  ChevronUp,
  Download,
  Trash,
  Info,
  Speed,
  PlaylistAdd,
  Brand,
  Return,
  Forward,
  Gear,
  User,
  Folder,
  Sort,
  PlayStack,
  Pencil,
  ArrowUpRight,
  Check,
  Sliders,
  MinusCircle,
  Count
};

namespace detail {

using Microsoft::WRL::ComPtr;

struct IconGlyph {
  ComPtr<ID2D1PathGeometry> stroke;
  ComPtr<ID2D1PathGeometry> fill;
};

inline void add_line(ID2D1GeometrySink* s, float x1, float y1, float x2, float y2) {
  s->BeginFigure({x1, y1}, D2D1_FIGURE_BEGIN_HOLLOW);
  s->AddLine({x2, y2});
  s->EndFigure(D2D1_FIGURE_END_OPEN);
}

inline void add_poly(ID2D1GeometrySink* s, std::initializer_list<D2D1_POINT_2F> pts, bool closed = false, bool filled = false) {
  if (pts.size() < 2) return;
  auto it = pts.begin();
  s->BeginFigure(*it++, filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
  for (; it != pts.end(); ++it) s->AddLine(*it);
  s->EndFigure(closed ? D2D1_FIGURE_END_CLOSED : D2D1_FIGURE_END_OPEN);
}

inline void add_circle(ID2D1GeometrySink* s, float cx, float cy, float r, bool filled = false) {
  const D2D1_SIZE_F sz{r, r};
  s->BeginFigure({cx + r, cy}, filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
  s->AddArc({{cx - r, cy}, sz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
  s->AddArc({{cx + r, cy}, sz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
  s->EndFigure(D2D1_FIGURE_END_CLOSED);
}

inline void add_round_rect(ID2D1GeometrySink* s, float x, float y, float w, float h, float r, bool filled) {
  const D2D1_SIZE_F sz{r, r};
  s->BeginFigure({x + r, y}, filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
  s->AddLine({x + w - r, y});
  s->AddArc({{x + w, y + r}, sz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
  s->AddLine({x + w, y + h - r});
  s->AddArc({{x + w - r, y + h}, sz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
  s->AddLine({x + r, y + h});
  s->AddArc({{x, y + h - r}, sz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
  s->AddLine({x, y + r});
  s->AddArc({{x + r, y}, sz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
  s->EndFigure(D2D1_FIGURE_END_CLOSED);
}

inline void add_heart(ID2D1GeometrySink* s, bool filled) {
  s->BeginFigure({12.0f, 20.2f}, filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
  s->AddBezier({{12.0f, 20.2f}, {3.0f, 14.8f}, {3.0f, 8.85f}});
  s->AddBezier({{3.0f, 6.1f}, {5.2f, 4.0f}, {7.85f, 4.0f}});
  s->AddBezier({{9.41f, 4.0f}, {10.75f, 4.66f}, {12.0f, 6.0f}});
  s->AddBezier({{13.25f, 4.66f}, {14.59f, 4.0f}, {16.15f, 4.0f}});
  s->AddBezier({{18.8f, 4.0f}, {21.0f, 6.1f}, {21.0f, 8.85f}});
  s->AddBezier({{21.0f, 14.8f}, {12.0f, 20.2f}, {12.0f, 20.2f}});
  s->EndFigure(D2D1_FIGURE_END_CLOSED);
}

inline void add_skip_tri(ID2D1GeometrySink* s, bool forward) {
  if (forward) {
    s->BeginFigure({5.5f, 6.4f}, D2D1_FIGURE_BEGIN_FILLED);
    s->AddBezier({{5.5f, 5.35f}, {6.66f, 4.72f}, {7.56f, 5.28f}});
    s->AddLine({15.16f, 10.88f});
    s->AddBezier({{15.9f, 11.42f}, {15.9f, 12.58f}, {15.16f, 13.12f}});
    s->AddLine({7.56f, 18.72f});
    s->AddBezier({{6.66f, 19.28f}, {5.5f, 18.65f}, {5.5f, 17.6f}});
  } else {
    s->BeginFigure({18.5f, 6.4f}, D2D1_FIGURE_BEGIN_FILLED);
    s->AddBezier({{18.5f, 5.35f}, {17.34f, 4.72f}, {16.44f, 5.28f}});
    s->AddLine({8.84f, 10.88f});
    s->AddBezier({{8.1f, 11.42f}, {8.1f, 12.58f}, {8.84f, 13.12f}});
    s->AddLine({16.44f, 18.72f});
    s->AddBezier({{17.34f, 19.28f}, {18.5f, 18.65f}, {18.5f, 17.6f}});
  }
  s->EndFigure(D2D1_FIGURE_END_CLOSED);
}

template <typename Fn>
inline ComPtr<ID2D1PathGeometry> build_geo(ID2D1Factory* factory, Fn&& fn) {
  ComPtr<ID2D1PathGeometry> geo;
  if (FAILED(factory->CreatePathGeometry(geo.GetAddressOf())) || !geo) return nullptr;
  ComPtr<ID2D1GeometrySink> sink;
  if (FAILED(geo->Open(sink.GetAddressOf())) || !sink) return nullptr;
  fn(sink.Get());
  sink->Close();
  return geo;
}

inline IconGlyph create_glyph(ID2D1Factory* f, IconKind k) {
  IconGlyph g;
  switch (k) {
    case IconKind::Play:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        s->BeginFigure({7.5f, 5.4f}, D2D1_FIGURE_BEGIN_FILLED);
        s->AddBezier({{7.5f, 4.25f}, {8.75f, 3.55f}, {9.74f, 4.14f}});
        s->AddLine({19.94f, 10.74f});
        s->AddBezier({{20.84f, 11.32f}, {20.84f, 12.68f}, {19.94f, 13.26f}});
        s->AddLine({9.74f, 19.86f});
        s->AddBezier({{8.75f, 20.45f}, {7.5f, 19.75f}, {7.5f, 18.6f}});
        s->EndFigure(D2D1_FIGURE_END_CLOSED);
      });
      break;
    case IconKind::Pause:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        add_round_rect(s, 6.0f, 4.5f, 4.2f, 15.0f, 1.6f, true);
        add_round_rect(s, 13.8f, 4.5f, 4.2f, 15.0f, 1.6f, true);
      });
      break;
    case IconKind::Prev:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        add_round_rect(s, 5.0f, 5.5f, 2.4f, 13.0f, 1.2f, true);
        add_skip_tri(s, false);
      });
      break;
    case IconKind::Next:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        add_skip_tri(s, true);
        add_round_rect(s, 16.6f, 5.5f, 2.4f, 13.0f, 1.2f, true);
      });
      break;
    case IconKind::Heart:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) { add_heart(s, false); });
      break;
    case IconKind::HeartFill:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) { add_heart(s, true); });
      break;
    case IconKind::Repeat:
    case IconKind::Repeat1: {
      const bool one = (k == IconKind::Repeat1);
      g.stroke = build_geo(f, [one](ID2D1GeometrySink* s) {
        s->BeginFigure({4.0f, 11.0f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddLine({4.0f, 9.5f});
        s->AddArc({{7.0f, 6.5f}, {3.0f, 3.0f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->AddLine({one ? 14.6f : 17.4f, 6.5f});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
        s->BeginFigure({20.0f, 13.0f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddLine({20.0f, 14.5f});
        s->AddArc({{17.0f, 17.5f}, {3.0f, 3.0f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->AddLine({6.6f, 17.5f});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
        if (one) add_poly(s, {{18.6f, 5.4f}, {20.1f, 4.1f}, {20.1f, 9.5f}});
      });
      g.fill = build_geo(f, [one](ID2D1GeometrySink* s) {
        if (one) add_poly(s, {{13.4f, 3.8f}, {17.4f, 6.5f}, {13.4f, 9.2f}}, true, true);
        else add_poly(s, {{16.2f, 3.8f}, {20.3f, 6.5f}, {16.2f, 9.2f}}, true, true);
        add_poly(s, {{7.8f, 14.8f}, {3.7f, 17.5f}, {7.8f, 20.2f}}, true, true);
      });
      break;
    }
    case IconKind::Shuffle:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{3.5f, 17.5f}, {7.0f, 17.5f}, {15.2f, 6.5f}, {17.7f, 6.5f}});
        add_poly(s, {{3.5f, 6.5f}, {7.0f, 6.5f}, {9.8f, 9.8f}});
        add_poly(s, {{12.9f, 14.4f}, {15.2f, 17.5f}, {17.7f, 17.5f}});
      });
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{16.4f, 3.8f}, {20.5f, 6.5f}, {16.4f, 9.2f}}, true, true);
        add_poly(s, {{16.4f, 14.8f}, {20.5f, 17.5f}, {16.4f, 20.2f}}, true, true);
      });
      break;
    case IconKind::Order:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 3.5f, 6.5f, 13.5f, 6.5f);
        add_line(s, 3.5f, 12.0f, 13.5f, 12.0f);
        add_line(s, 3.5f, 17.5f, 10.5f, 17.5f);
        add_line(s, 17.5f, 7.0f, 17.5f, 17.5f);
        add_poly(s, {{14.5f, 14.5f}, {17.5f, 17.5f}, {20.5f, 14.5f}});
      });
      break;
    case IconKind::Sleep:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        s->BeginFigure({16.4f, 17.2f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{8.8f, 7.6f}, {6.6f, 6.6f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_LARGE});
        s->AddArc({{16.4f, 17.2f}, {5.2f, 5.2f}, 0.0f, D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_CLOSED);
        add_poly(s, {{13.0f, 3.4f}, {16.2f, 3.4f}, {13.0f, 6.8f}, {16.2f, 6.8f}});
        add_poly(s, {{17.8f, 7.2f}, {20.5f, 7.2f}, {17.8f, 10.0f}, {20.5f, 10.0f}});
        add_poly(s, {{14.2f, 10.5f}, {16.4f, 10.5f}, {14.2f, 12.8f}, {16.4f, 12.8f}});
      });
      break;
    case IconKind::Lyric:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_round_rect(s, 3.0f, 4.5f, 18.0f, 15.0f, 3.2f, false);
        add_line(s, 7.0f, 10.0f, 17.0f, 10.0f);
        add_line(s, 9.0f, 14.0f, 15.0f, 14.0f);
      });
      break;
    case IconKind::Queue:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 3.5f, 5.5f, 20.5f, 5.5f);
        add_line(s, 3.5f, 12.0f, 16.5f, 12.0f);
        add_line(s, 3.5f, 18.5f, 12.5f, 18.5f);
      });
      break;
    case IconKind::Vol:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{11.0f, 5.8f}, {6.4f, 9.2f}, {2.5f, 9.2f}, {2.5f, 14.8f}, {6.4f, 14.8f}, {11.0f, 18.2f}}, true);
        s->BeginFigure({15.2f, 9.1f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{15.2f, 14.9f}, {4.2f, 4.2f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
        s->BeginFigure({18.4f, 6.3f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{18.4f, 17.7f}, {8.2f, 8.2f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
      });
      break;
    case IconKind::VolMute:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{10.5f, 7.5f}, {14.0f, 4.8f}, {14.0f, 10.3f}});
        add_poly(s, {{14.0f, 14.5f}, {14.0f, 19.2f}, {9.2f, 15.6f}, {4.6f, 15.6f}, {4.6f, 9.4f}, {8.4f, 9.4f}});
        add_line(s, 3.8f, 3.8f, 20.2f, 20.2f);
      });
      break;
    case IconKind::Plus:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 12.0f, 5.0f, 12.0f, 19.0f);
        add_line(s, 5.0f, 12.0f, 19.0f, 12.0f);
      });
      break;
    case IconKind::Close:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 5.5f, 5.5f, 18.5f, 18.5f);
        add_line(s, 18.5f, 5.5f, 5.5f, 18.5f);
      });
      break;
    case IconKind::Music:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{9.5f, 17.5f}, {9.5f, 5.8f}, {20.0f, 3.8f}, {20.0f, 15.8f}});
        add_circle(s, 6.8f, 17.5f, 2.7f);
        add_circle(s, 17.3f, 15.8f, 2.7f);
      });
      break;
    case IconKind::Podcast:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_round_rect(s, 9.0f, 3.0f, 6.0f, 11.0f, 3.0f, false);
        s->BeginFigure({18.0f, 10.5f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddLine({18.0f, 12.0f});
        s->AddArc({{6.0f, 12.0f}, {6.0f, 6.0f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->AddLine({6.0f, 10.5f});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
        add_line(s, 12.0f, 18.0f, 12.0f, 21.0f);
        add_line(s, 8.5f, 21.0f, 15.5f, 21.0f);
      });
      break;
    case IconKind::Radio:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        for (float r : {4.4f, 7.2f, 10.0f}) {
          const float dx = r * 0.766f;
          const float dy = r * 0.643f;
          s->BeginFigure({12.0f - dx, 12.0f + dy}, D2D1_FIGURE_BEGIN_HOLLOW);
          s->AddArc({{12.0f - dx, 12.0f - dy}, {r, r}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
          s->EndFigure(D2D1_FIGURE_END_OPEN);
          s->BeginFigure({12.0f + dx, 12.0f - dy}, D2D1_FIGURE_BEGIN_HOLLOW);
          s->AddArc({{12.0f + dx, 12.0f + dy}, {r, r}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
          s->EndFigure(D2D1_FIGURE_END_OPEN);
        }
      });
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) { add_circle(s, 12.0f, 12.0f, 1.6f, true); });
      break;
    case IconKind::Alert:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 12.0f, 12.0f, 9.0f);
        add_line(s, 12.0f, 8.0f, 12.0f, 12.8f);
        add_line(s, 12.0f, 16.0f, 12.0f, 16.2f);
      });
      break;
    case IconKind::Globe:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 12.0f, 12.0f, 9.0f);
        add_line(s, 12.0f, 3.0f, 12.0f, 21.0f);
        add_line(s, 3.0f, 12.0f, 21.0f, 12.0f);
        const D2D1_SIZE_F msz{4.0f, 9.0f};
        s->BeginFigure({12.0f, 3.0f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{12.0f, 21.0f}, msz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->AddArc({{12.0f, 3.0f}, msz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_CLOSED);
        const D2D1_SIZE_F lsz{13.55f, 13.55f};
        s->BeginFigure({5.08f, 6.25f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{18.92f, 6.25f}, lsz, 0.0f, D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
        s->BeginFigure({5.08f, 17.75f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{18.92f, 17.75f}, lsz, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
      });
      break;
    case IconKind::Search:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 10.8f, 10.8f, 6.5f);
        add_line(s, 15.6f, 15.6f, 20.5f, 20.5f);
      });
      break;
    case IconKind::Menu:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 4.0f, 6.5f, 20.0f, 6.5f);
        add_line(s, 4.0f, 12.0f, 20.0f, 12.0f);
        add_line(s, 4.0f, 17.5f, 20.0f, 17.5f);
      });
      break;
    case IconKind::Back:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{15.0f, 5.5f}, {8.5f, 12.0f}, {15.0f, 18.5f}});
      });
      break;
    case IconKind::ChevronDown:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{5.5f, 9.0f}, {12.0f, 15.5f}, {18.5f, 9.0f}});
      });
      break;
    case IconKind::ChevronUp:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{5.5f, 15.0f}, {12.0f, 8.5f}, {18.5f, 15.0f}});
      });
      break;
    case IconKind::Download:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 12.0f, 4.0f, 12.0f, 15.2f);
        add_poly(s, {{7.8f, 11.2f}, {12.0f, 15.4f}, {16.2f, 11.2f}});
        add_line(s, 5.0f, 19.2f, 19.0f, 19.2f);
      });
      break;
    case IconKind::Trash:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 4.5f, 6.5f, 19.5f, 6.5f);
        add_poly(s, {{9.2f, 6.5f}, {9.2f, 4.2f}, {14.8f, 4.2f}, {14.8f, 6.5f}});
        add_poly(s, {{6.5f, 6.5f}, {7.5f, 19.5f}, {16.5f, 19.5f}, {17.5f, 6.5f}});
        add_line(s, 10.2f, 10.2f, 10.5f, 16.2f);
        add_line(s, 13.8f, 10.2f, 13.5f, 16.2f);
      });
      break;
    case IconKind::Info:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 12.0f, 12.0f, 9.0f);
        add_line(s, 12.0f, 8.0f, 12.0f, 8.25f);
        add_line(s, 12.0f, 11.2f, 12.0f, 16.5f);
      });
      break;
    case IconKind::Speed:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        s->BeginFigure({4.6f, 17.0f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{19.4f, 17.0f}, {8.6f, 8.6f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_LARGE});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
        add_line(s, 12.0f, 14.5f, 16.4f, 9.6f);
      });
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) { add_circle(s, 12.0f, 14.5f, 1.5f, true); });
      break;
    case IconKind::PlaylistAdd:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        s->SetFillMode(D2D1_FILL_MODE_ALTERNATE);
        add_circle(s, 7.5f, 8.2f, 4.7f, true);
        add_poly(s, {{6.75f, 5.6f}, {8.25f, 5.6f}, {8.25f, 7.45f}, {10.1f, 7.45f},
                     {10.1f, 8.95f}, {8.25f, 8.95f}, {8.25f, 10.8f}, {6.75f, 10.8f},
                     {6.75f, 8.95f}, {4.9f, 8.95f}, {4.9f, 7.45f}, {6.75f, 7.45f}}, true, true);
      });
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 14.5f, 6.2f, 20.5f, 6.2f);
        add_line(s, 14.5f, 10.2f, 20.5f, 10.2f);
        add_line(s, 3.5f, 15.2f, 20.5f, 15.2f);
        add_line(s, 3.5f, 19.2f, 20.5f, 19.2f);
      });
      break;
    case IconKind::Brand:
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        constexpr float kS = 24.0f / 64.0f;
        auto pt = [](float x, float y) -> D2D1_POINT_2F { return {x * kS, y * kS}; };
        // 1. 上方单音符
        s->BeginFigure(pt(33.15f, 23.1f), D2D1_FIGURE_BEGIN_FILLED);
        s->AddLine(pt(33.15f, 10.0f));
        s->AddBezier({pt(33.15f, 8.85f), pt(34.1f, 8.05f), pt(35.2f, 8.35f)});
        s->AddBezier({pt(39.45f, 9.5f), pt(43.35f, 12.4f), pt(44.5f, 16.5f)});
        s->AddBezier({pt(44.72f, 17.28f), pt(43.98f, 17.88f), pt(43.28f, 17.46f)});
        s->AddBezier({pt(41.13f, 16.14f), pt(38.63f, 15.14f), pt(36.35f, 14.8f)});
        s->AddLine(pt(36.35f, 23.1f));
        s->EndFigure(D2D1_FIGURE_END_CLOSED);
        // 2. 下方双连音符
        s->BeginFigure(pt(22.55f, 48.9f), D2D1_FIGURE_BEGIN_FILLED);
        s->AddLine(pt(22.55f, 35.9f));
        s->AddBezier({pt(22.55f, 34.85f), pt(23.3f, 33.95f), pt(24.33f, 33.78f)});
        s->AddLine(pt(45.58f, 30.63f));
        s->AddBezier({pt(46.76f, 30.45f), pt(47.75f, 31.37f), pt(47.75f, 32.57f)});
        s->AddLine(pt(47.75f, 45.7f));
        s->AddLine(pt(44.55f, 45.7f));
        s->AddLine(pt(44.55f, 36.9f));
        s->AddBezier({pt(44.55f, 36.44f), pt(44.15f, 36.08f), pt(43.69f, 36.15f)});
        s->AddLine(pt(26.45f, 38.7f));
        s->AddBezier({pt(26.05f, 38.76f), pt(25.75f, 39.1f), pt(25.75f, 39.51f)});
        s->AddLine(pt(25.75f, 48.9f));
        s->EndFigure(D2D1_FIGURE_END_CLOSED);
        // 3. 三个倾斜椭圆符头（-19°）
        constexpr float kRx = 5.3f * kS, kRy = 3.9f * kS;
        constexpr float kCos = 0.9455186f, kSin = -0.3255682f;  // cos(-19°), sin(-19°)
        constexpr float kHeads[3][2] = {{31.2f, 23.6f}, {20.6f, 49.4f}, {42.6f, 46.2f}};
        for (const auto& h : kHeads) {
          float cx = h[0] * kS, cy = h[1] * kS;
          D2D1_POINT_2F p0{cx + kRx * kCos, cy + kRx * kSin};
          D2D1_POINT_2F p1{cx - kRx * kCos, cy - kRx * kSin};
          s->BeginFigure(p0, D2D1_FIGURE_BEGIN_FILLED);
          s->AddArc({p1, {kRx, kRy}, -19.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
          s->AddArc({p0, {kRx, kRy}, -19.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
          s->EndFigure(D2D1_FIGURE_END_CLOSED);
        }
      });
      break;
    case IconKind::Return:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{18.0f, 6.5f}, {18.0f, 14.5f}, {6.5f, 14.5f}});
        add_poly(s, {{10.5f, 10.5f}, {6.5f, 14.5f}, {10.5f, 18.5f}});
      });
      break;
    case IconKind::Forward:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{9.0f, 5.5f}, {15.5f, 12.0f}, {9.0f, 18.5f}});
      });
      break;
    case IconKind::Gear:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 12.0f, 12.0f, 3.2f);
        add_circle(s, 12.0f, 12.0f, 6.8f);
        add_line(s, 12.0f, 2.8f, 12.0f, 5.2f);
        add_line(s, 12.0f, 18.8f, 12.0f, 21.2f);
        add_line(s, 2.8f, 12.0f, 5.2f, 12.0f);
        add_line(s, 18.8f, 12.0f, 21.2f, 12.0f);
        add_line(s, 5.5f, 5.5f, 7.2f, 7.2f);
        add_line(s, 16.8f, 16.8f, 18.5f, 18.5f);
        add_line(s, 18.5f, 5.5f, 16.8f, 7.2f);
        add_line(s, 7.2f, 16.8f, 5.5f, 18.5f);
      });
      break;
    case IconKind::User:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 12.0f, 8.0f, 3.8f);
        s->BeginFigure({4.8f, 19.6f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddArc({{19.2f, 19.6f}, {7.6f, 6.6f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
      });
      break;
    case IconKind::Folder:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{3.5f, 6.0f}, {9.5f, 6.0f}, {11.5f, 8.2f}, {20.5f, 8.2f}, {20.5f, 18.5f}, {3.5f, 18.5f}}, true);
      });
      break;
    case IconKind::Sort:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 8.0f, 5.5f, 8.0f, 18.5f);
        add_poly(s, {{5.0f, 8.5f}, {8.0f, 5.5f}, {11.0f, 8.5f}});
        add_line(s, 16.0f, 5.5f, 16.0f, 18.5f);
        add_poly(s, {{13.0f, 15.5f}, {16.0f, 18.5f}, {19.0f, 15.5f}});
      });
      break;
    case IconKind::PlayStack:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_round_rect(s, 7.5f, 7.5f, 12.5f, 12.5f, 2.5f, false);
        s->BeginFigure({4.5f, 16.0f}, D2D1_FIGURE_BEGIN_HOLLOW);
        s->AddLine({4.5f, 6.8f});
        s->AddArc({{6.8f, 4.5f}, {2.3f, 2.3f}, 0.0f, D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL});
        s->AddLine({16.0f, 4.5f});
        s->EndFigure(D2D1_FIGURE_END_OPEN);
      });
      g.fill = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{11.8f, 11.0f}, {16.6f, 13.75f}, {11.8f, 16.5f}}, true, true);
      });
      break;
    case IconKind::Pencil:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{4.5f, 19.5f}, {6.0f, 14.2f}, {15.6f, 4.6f}, {19.4f, 8.4f}, {9.8f, 18.0f}}, true);
        add_line(s, 13.4f, 6.8f, 17.2f, 10.6f);
      });
      break;
    case IconKind::ArrowUpRight:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 6.2f, 17.8f, 17.8f, 6.2f);
        add_poly(s, {{9.2f, 6.2f}, {17.8f, 6.2f}, {17.8f, 14.8f}});
      });
      break;
    case IconKind::Check:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_poly(s, {{5.5f, 12.5f}, {10.0f, 17.0f}, {18.5f, 7.5f}});
      });
      break;
    case IconKind::Sliders:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_line(s, 3.5f, 6.0f, 13.5f, 6.0f);
        add_line(s, 17.5f, 6.0f, 20.5f, 6.0f);
        add_circle(s, 15.5f, 6.0f, 2.0f);
        add_line(s, 3.5f, 12.0f, 6.5f, 12.0f);
        add_line(s, 10.5f, 12.0f, 20.5f, 12.0f);
        add_circle(s, 8.5f, 12.0f, 2.0f);
        add_line(s, 3.5f, 18.0f, 12.0f, 18.0f);
        add_line(s, 16.0f, 18.0f, 20.5f, 18.0f);
        add_circle(s, 14.0f, 18.0f, 2.0f);
      });
      break;
    case IconKind::MinusCircle:
      g.stroke = build_geo(f, [](ID2D1GeometrySink* s) {
        add_circle(s, 12.0f, 12.0f, 9.0f);
        add_line(s, 8.5f, 12.0f, 15.5f, 12.0f);
      });
      break;
    default: break;
  }
  return g;
}

}  // namespace detail

class IconRenderer {
 public:
  void reset() {
    cached_factory_.Reset();
    round_stroke_.Reset();
    for (auto& g : glyphs_) { g.stroke.Reset(); g.fill.Reset(); }
  }

  void draw(ID2D1DeviceContext* dc, ID2D1SolidColorBrush* brush,
            D2D1_RECT_F rc, IconKind kind, float size = 18.0f, float stroke_width = 1.85f) const {
    if (!dc || !brush || kind >= IconKind::Count) return;
    detail::ComPtr<ID2D1Factory> factory;
    dc->GetFactory(factory.GetAddressOf());
    if (!factory) return;
    if (cached_factory_.Get() != factory.Get()) {
      cached_factory_ = factory;
      round_stroke_.Reset();
      for (auto& g : glyphs_) { g.stroke.Reset(); g.fill.Reset(); }
      D2D1_STROKE_STYLE_PROPERTIES props = D2D1::StrokeStyleProperties(
          D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND);
      factory->CreateStrokeStyle(props, nullptr, 0, round_stroke_.GetAddressOf());
    }
    auto& g = glyphs_[static_cast<size_t>(kind)];
    if (!g.stroke && !g.fill) g = detail::create_glyph(factory.Get(), kind);

    const float s = size / 24.0f;
    const float ox = (rc.left + rc.right - size) * 0.5f;
    const float oy = (rc.top + rc.bottom - size) * 0.5f;
    D2D1_MATRIX_3X2_F prev;
    dc->GetTransform(&prev);
    dc->SetTransform(D2D1::Matrix3x2F::Scale(s, s) * D2D1::Matrix3x2F::Translation(ox, oy) * prev);
    if (g.stroke) dc->DrawGeometry(g.stroke.Get(), brush, stroke_width, round_stroke_.Get());
    if (g.fill) dc->FillGeometry(g.fill.Get(), brush);
    dc->SetTransform(prev);
  }

 private:
  mutable detail::ComPtr<ID2D1Factory> cached_factory_;
  mutable detail::ComPtr<ID2D1StrokeStyle> round_stroke_;
  mutable std::array<detail::IconGlyph, static_cast<size_t>(IconKind::Count)> glyphs_;
};

}  // namespace muziko
