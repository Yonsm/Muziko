#!/usr/bin/env bash
set -euo pipefail

# Muziko Apple 权威可复现发布构建入口（macOS / iOS / tvOS）：
# - 通过 xcrun 与当前选定的 Xcode / DEVELOPER_DIR 动态发现工具链与 SDK，零硬编码开发者路径
# - 统一部署版本（macOS 14.0 / iOS 16.0 / tvOS 16.0）、版本号（源自 Git Tag）与权限元数据
# - Go c-archive 产物写入临时构建目录，不污染仓库跟踪文件

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER_DIR="$ROOT_DIR/server"
APPLE_DIR="$ROOT_DIR/apple"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"

export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"

# 加载本地 .env（仅填充未在环境中设置的变量，避免覆盖 CI Secrets）
if [ -f "$ROOT_DIR/.env" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"; line="${line#"${line%%[![:space:]]*}"}"
    [ -z "$line" ] || [[ "$line" == \#* ]] || [[ "$line" != *=* ]] && continue
    k="${line%%=*}"; v="${line#*=}"; k="${k%"${k##*[![:space:]]}"}"
    [[ "$v" =~ ^\".*\"$ || "$v" =~ ^\'.*\'$ ]] && v="${v:1:${#v}-2}"
    [[ "$v" == "~/"* ]] && v="$HOME/${v#~/}"
    [ -z "${!k+x}" ] && export "$k=$v"
  done < "$ROOT_DIR/.env"
fi

APP_VERSION="$(bash "$ROOT_DIR/version.sh" "${MUZIKO_VERSION:-}")"
APP_BUILD="$(bash "$ROOT_DIR/version.sh" --code "$APP_VERSION")"
MACOS_MIN="${MACOS_MIN:-14.0}"
IOS_MIN="${IOS_MIN:-16.0}"
TVOS_MIN="${TVOS_MIN:-16.0}"
MACOS_ARCH="${MACOS_ARCH:-arm64}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"

ACTIVE_DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# 发现 swiftc（优先 xcrun，回退 PATH）
resolve_swiftc() {
  local found=""
  if found="$(xcrun --find swiftc 2>/dev/null)" && [ -x "$found" ]; then
    echo "$found"
    return 0
  fi
  if command -v swiftc >/dev/null 2>&1; then
    command -v swiftc
    return 0
  fi
  echo "ERROR: 未找到可用的 swiftc，请安装 Xcode 或 Command Line Tools" >&2
  return 1
}

# 发现平台 SDK：优先 xcrun；若当前仅为 CLT 或 Xcode 协议未确认，可在 XCODE_DEVELOPER_DIR 中读取平台 SDK
resolve_sdk() {
  local sdk_name="$1"
  local platform_dir_name="$2"
  local sdk_dir_name="$3"

  local path=""
  if path="$(xcrun --show-sdk-path --sdk "$sdk_name" 2>/dev/null)" && [ -d "$path" ]; then
    echo "$path"
    return 0
  fi

  local candidate_devs=()
  [ -n "${XCODE_DEVELOPER_DIR:-}" ] && candidate_devs+=("$XCODE_DEVELOPER_DIR")
  [ -n "$ACTIVE_DEV_DIR" ] && candidate_devs+=("$ACTIVE_DEV_DIR")
  candidate_devs+=("/Applications/Xcode.app/Contents/Developer")

  local dev
  for dev in "${candidate_devs[@]}"; do
    local p="$dev/Platforms/${platform_dir_name}.platform/Developer/SDKs/${sdk_dir_name}.sdk"
    if [ -d "$p" ]; then
      echo "$p"
      return 0
    fi
  done
  return 1
}

resolve_plugin_dir() {
  local sdk_path="$1"
  if [ -n "${SWIFT_PLUGIN_PATH:-}" ] && [ -d "$SWIFT_PLUGIN_PATH" ] && ls "$SWIFT_PLUGIN_PATH"/*SwiftUIMacros* >/dev/null 2>&1; then
    echo "$SWIFT_PLUGIN_PATH"
    return 0
  fi
  local platform_root
  platform_root="$(cd "$sdk_path/../.." && pwd)"
  local p="$platform_root/usr/lib/swift/host/plugins"
  if [ -d "$p" ] && ls "$p"/*SwiftUIMacros* >/dev/null 2>&1; then
    echo "$p"
    return 0
  fi
  # CLT 场景下 macOS SDK 位于 CommandLineTools/SDKs，不含 SwiftUIMacros，自动从选定 Xcode 定位宏插件目录
  local dev
  for dev in "${XCODE_DEVELOPER_DIR:-}" "$ACTIVE_DEV_DIR" /Applications/Xcode.app/Contents/Developer; do
    [ -z "$dev" ] && continue
    local cand="$dev/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
    if [ -d "$cand" ] && ls "$cand"/*SwiftUIMacros* >/dev/null 2>&1; then
      echo "$cand"
      return 0
    fi
  done
  echo ""
}

resolve_swift_lib_dir() {
  local sdk_path="$1"
  local lib_subdir="$2"
  local dev_root
  dev_root="$(cd "$sdk_path/../../../.." && pwd)"
  local p="$dev_root/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/$lib_subdir"
  if [ -d "$p" ]; then
    echo "$p"
    return 0
  fi
  echo ""
}

SWIFTC="$(resolve_swiftc)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/muziko-apple.XXXXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
mkdir -p "$DIST_DIR"

CORE_SRCS=("$APPLE_DIR"/Sources/MuzikoCore/*.swift)
APP_SRCS=("$APPLE_DIR"/Sources/MuzikoApp/*.swift)
BUILD_SUMMARY=()

# 统一图标渲染器（macOS/iOS 瓷白音符 + tvOS 瓷白唱片分层卡，共享矢量路径且只编译一次）
ensure_icon_gen() {
  local icon_gen="$WORK_DIR/gen_icon"
  [ -x "$icon_gen" ] && return 0
  local sdk="${1:-$(resolve_sdk macosx MacOSX MacOSX 2>/dev/null || true)}"
  [ -n "$sdk" ] || return 1
  cat > "$WORK_DIR/gen_icon.swift" <<'SWIFT'
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { exit(1) }

func renderPNG(w: Int, h: Int, draw: (CGContext, CGRect) -> Void) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    draw(ctx, CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
func renderPNG(px: Int, draw: (CGContext, CGRect) -> Void) -> Data { renderPNG(w: px, h: px, draw: draw) }

/// 苹果连续曲率超椭圆（Continuous Squircle，近似 macOS Big Sur/Sonoma HIG 图标轮廓）
func continuousSquircle(in rect: CGRect, cornerRadius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let x0 = rect.minX, y0 = rect.minY, x1 = rect.maxX, y1 = rect.maxY
    let k = min(r * 1.18, min(rect.width, rect.height) * 0.5)
    let c = k * 0.45
    p.move(to: CGPoint(x: x0 + k, y: y1))
    p.addLine(to: CGPoint(x: x1 - k, y: y1))
    p.addCurve(to: CGPoint(x: x1, y: y1 - k), control1: CGPoint(x: x1 - c, y: y1), control2: CGPoint(x: x1, y: y1 - c))
    p.addLine(to: CGPoint(x: x1, y: y0 + k))
    p.addCurve(to: CGPoint(x: x1 - k, y: y0), control1: CGPoint(x: x1, y: y0 + c), control2: CGPoint(x: x1 - c, y: y0))
    p.addLine(to: CGPoint(x: x0 + k, y: y0))
    p.addCurve(to: CGPoint(x: x0, y: y0 + k), control1: CGPoint(x: x0 + c, y: y0), control2: CGPoint(x: x0, y: y0 + c))
    p.addLine(to: CGPoint(x: x0, y: y1 - k))
    p.addCurve(to: CGPoint(x: x0 + k, y: y1), control1: CGPoint(x: x0, y: y1 - c), control2: CGPoint(x: x0 + c, y: y1))
    p.closeSubpath()
    return p
}

/// 精修「众乐乐」纯矢量三音符路径（基于 64×64 坐标系，映射至任意目标矩形；CoreGraphics Y 轴向上）
func muzikoNotesPath(in rect: CGRect) -> CGPath {
    let s = min(rect.width, rect.height) / 64.0
    let ox = rect.minX + (rect.width - 64.0 * s) * 0.5
    let oy = rect.minY + (rect.height - 64.0 * s) * 0.5
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: ox + x * s, y: oy + (64.0 - y) * s)
    }

    let p = CGMutablePath()

    // 1. 顶部单音符（逆时针绕向，与 addEllipse 一致保证实心填充）
    p.move(to: pt(36.35, 23.1))
    p.addLine(to: pt(36.35, 14.8))
    p.addCurve(to: pt(43.28, 17.46), control1: pt(38.63, 15.14), control2: pt(41.13, 16.14))
    p.addCurve(to: pt(44.5, 16.5), control1: pt(43.98, 17.88), control2: pt(44.72, 17.28))
    p.addCurve(to: pt(35.2, 8.35), control1: pt(43.35, 12.4), control2: pt(39.45, 9.5))
    p.addCurve(to: pt(33.15, 10.0), control1: pt(34.1, 8.05), control2: pt(33.15, 8.85))
    p.addLine(to: pt(33.15, 23.1))
    p.closeSubpath()

    // 2. 底部双连音符（逆时针绕向，平行斜连梁 + 内角柔化）
    p.move(to: pt(25.75, 48.9))
    p.addLine(to: pt(25.75, 39.51))
    p.addCurve(to: pt(26.45, 38.7), control1: pt(25.75, 39.1), control2: pt(26.05, 38.76))
    p.addLine(to: pt(43.69, 36.15))
    p.addCurve(to: pt(44.55, 36.9), control1: pt(44.15, 36.08), control2: pt(44.55, 36.44))
    p.addLine(to: pt(44.55, 45.7))
    p.addLine(to: pt(47.75, 45.7))
    p.addLine(to: pt(47.75, 32.57))
    p.addCurve(to: pt(45.58, 30.63), control1: pt(47.75, 31.37), control2: pt(46.76, 30.45))
    p.addLine(to: pt(24.33, 33.78))
    p.addCurve(to: pt(22.55, 35.9), control1: pt(23.3, 33.95), control2: pt(22.55, 34.85))
    p.addLine(to: pt(22.55, 48.9))
    p.closeSubpath()

    // 3. 三个倾斜椭圆符头（SVG rotate(-19°) 在 Y 向上坐标系中对应 +19°）
    let heads: [(CGFloat, CGFloat)] = [(31.2, 23.6), (20.6, 49.4), (42.6, 46.2)]
    let rx = 5.3 * s, ry = 3.9 * s
    for (cx, cy) in heads {
        let c = pt(cx, cy)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: 19.0 * .pi / 180.0)
        p.addEllipse(in: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: t)
    }
    return p
}

func drawCeramicNotes(ctx: CGContext, rect: CGRect, noteInsetRatio: CGFloat) {
    let cs = CGColorSpaceCreateDeviceRGB()
    // 温润瓷白底板渐变
    let bgColors = [
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1.0])!,
        CGColor(colorSpace: cs, components: [0.988, 0.986, 0.992, 1.0])!,
        CGColor(colorSpace: cs, components: [0.945, 0.938, 0.955, 1.0])!
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.56, 1.0])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])

    // 顶部柔和瓷釉微光
    let glowColors = [
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.85])!,
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.0])!
    ] as CFArray
    let glowGrad = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0])!
    let glowCenter = CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.14)
    ctx.drawRadialGradient(glowGrad, startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: rect.width * 0.58, options: [])

    drawCrimsonNotes(ctx: ctx, in: rect.insetBy(dx: rect.width * noteInsetRatio, dy: rect.height * noteInsetRatio), shadowBlur: rect.width * 0.026, shadowAlpha: 0.22)
}

func drawCrimsonNotes(ctx: CGContext, in noteRect: CGRect, shadowBlur: CGFloat, shadowAlpha: CGFloat) {
    let cs = CGColorSpaceCreateDeviceRGB(), notes = muzikoNotesPath(in: noteRect)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -noteRect.height * 0.025), blur: shadowBlur, color: CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, shadowAlpha])!)
    ctx.addPath(notes); ctx.setFillColor(CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 1])!); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(notes); ctx.clip()
    let ng = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [1.0, 0.275, 0.375, 1])!,
        CGColor(colorSpace: cs, components: [0.980, 0.137, 0.231, 1])!,
        CGColor(colorSpace: cs, components: [0.845, 0.062, 0.180, 1])!
    ] as CFArray, locations: [0, 0.52, 1])!
    ctx.drawLinearGradient(ng, start: CGPoint(x: noteRect.midX - noteRect.width * 0.12, y: noteRect.maxY), end: CGPoint(x: noteRect.midX + noteRect.width * 0.12, y: noteRect.minY), options: [])
    ctx.restoreGState()
}

/// 瓷白唱片 TV 品牌卡（复用 muzikoNotesPath，支持 back / front 分层渲染）
func drawTVBack(ctx: CGContext, rect: CGRect) {
    let cs = CGColorSpaceCreateDeviceRGB(), w = rect.width, h = rect.height
    let bg = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 1])!,
        CGColor(colorSpace: cs, components: [0.984, 0.978, 0.984, 1])!,
        CGColor(colorSpace: cs, components: [0.955, 0.935, 0.949, 1])!
    ] as CFArray, locations: [0, 0.56, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
    let vc = CGPoint(x: w * 0.98, y: h * 0.50), dr = h * 0.78
    let dg = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 0.065])!,
        CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 0])!
    ] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(dg, startCenter: vc, startRadius: dr * 0.18, endCenter: vc, endRadius: dr, options: [])
    for ratio: CGFloat in [0.95, 0.83, 0.71, 0.59, 0.47, 0.35] {
        let r = dr * ratio
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, ratio == 0.35 ? 0.14 : 0.065])!)
        ctx.setLineWidth(max(1.0, h * 0.004))
        ctx.strokeEllipse(in: CGRect(x: vc.x - r, y: vc.y - r, width: r * 2, height: r * 2))
    }
    let lr = dr * 0.24
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 0.13])!)
    ctx.fillEllipse(in: CGRect(x: vc.x - lr, y: vc.y - lr, width: lr * 2, height: lr * 2))
    let gc = CGPoint(x: w * 0.28, y: h * 0.50)
    let gg = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 0.10])!,
        CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 0.03])!,
        CGColor(colorSpace: cs, components: [0.98, 0.137, 0.231, 0])!
    ] as CFArray, locations: [0, 0.48, 1])!
    ctx.drawRadialGradient(gg, startCenter: gc, startRadius: 0, endCenter: gc, endRadius: h * 0.60, options: [])
}

func drawTVFront(ctx: CGContext, rect: CGRect) {
    let w = rect.width, h = rect.height
    let tf = NSFont(name: "PingFangSC-Semibold", size: h * 0.215) ?? NSFont.systemFont(ofSize: h * 0.215, weight: .semibold)
    let sf = NSFont(name: "SFProDisplay-Medium", size: h * 0.086) ?? NSFont.systemFont(ofSize: h * 0.086, weight: .medium)
    let ts = NSAttributedString(string: "众乐乐", attributes: [.font: tf, .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1), .kern: h * 0.016])
    let ss = NSAttributedString(string: "MUZIKO", attributes: [.font: sf, .foregroundColor: NSColor(calibratedRed: 0.42, green: 0.44, blue: 0.50, alpha: 0.92), .kern: h * 0.042])
    let tSz = ts.size(), sSz = ss.size(), iconSize = h * 0.49, gapX = w * 0.035
    let iconX = (w - (iconSize + gapX + max(tSz.width, sSz.width))) * 0.5 - w * 0.012
    drawCrimsonNotes(ctx: ctx, in: CGRect(x: iconX, y: (h - iconSize) * 0.5, width: iconSize, height: iconSize), shadowBlur: h * 0.045, shadowAlpha: 0.24)
    let textX = iconX + iconSize + gapX, gapY = h * 0.012, baseY = (h - (tSz.height + gapY + sSz.height)) * 0.5 + h * 0.006
    ss.draw(at: NSPoint(x: textX + h * 0.010, y: baseY))
    ts.draw(at: NSPoint(x: textX, y: baseY + sSz.height + gapY))
}

if args[1] == "--tv" {
    guard args.count >= 6, let w = Int(args[4]), let h = Int(args[5]) else { exit(1) }
    let data = renderPNG(w: w, h: h) { ctx, r in
        if args[2] == "back" || args[2] == "combined" { drawTVBack(ctx: ctx, rect: r) }
        if args[2] == "front" || args[2] == "combined" { drawTVFront(ctx: ctx, rect: r) }
    }
    try data.write(to: URL(fileURLWithPath: args[3]))
    exit(0)
}

let masterData = renderPNG(px: 1024) { ctx, bounds in
    let cs = CGColorSpaceCreateDeviceRGB()
    let inset: CGFloat = 100
    let rect = bounds.insetBy(dx: inset, dy: inset)
    let squircle = continuousSquircle(in: rect, cornerRadius: rect.width * 0.225)

    // 双层外投影（环境柔影 + 底部接触影）
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 30, color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.20])!)
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 8, color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.10])!)
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1, 1, 1, 1])!)
    ctx.fillPath()
    ctx.restoreGState()

    // 裁切至超椭圆内绘制瓷白底板与宝石红三音符
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    drawCeramicNotes(ctx: ctx, rect: rect, noteInsetRatio: 0.06)

    // 顶部内高光细边（陶瓷釉面反射感）
    let innerSquircle = continuousSquircle(in: rect.insetBy(dx: 1.5, dy: 1.5), cornerRadius: (rect.width - 3) * 0.225)
    ctx.addPath(innerSquircle)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, 0.92])!)
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    // 极轻外描边（浅色壁纸下清晰收口）
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [0, 0, 0, 0.065])!)
    ctx.setLineWidth(2)
    ctx.strokePath()
}

try masterData.write(to: URL(fileURLWithPath: args[1]))
guard let masterImg = NSImage(data: masterData) else { exit(1) }

let chunks: [(String, Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64),
    ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)
]
var body = Data()
for (tag, sz) in chunks {
    let png = (sz == 1024) ? masterData : renderPNG(px: sz) { _, bounds in
        masterImg.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0)
    }
    body.append(contentsOf: tag.utf8)
    var len = UInt32(png.count + 8).bigEndian
    body.append(Data(bytes: &len, count: 4))
    body.append(png)
}
var icns = Data("icns".utf8)
var total = UInt32(body.count + 8).bigEndian
icns.append(Data(bytes: &total, count: 4))
icns.append(body)
try icns.write(to: URL(fileURLWithPath: args[2]))

// 可选：同步输出满铺不透明 PNG（供 PWA / iOS AppIcon 使用）
if args.count >= 5 {
    for (idx, sz) in [(3, 512), (4, 180)] {
        let data = renderPNG(px: sz) { ctx, bounds in
            drawCeramicNotes(ctx: ctx, rect: bounds, noteInsetRatio: 0.085)
        }
        try data.write(to: URL(fileURLWithPath: args[idx]))
    }
}
SWIFT
  "$SWIFTC" -O -sdk "$sdk" -framework AppKit "$WORK_DIR/gen_icon.swift" -o "$icon_gen"
}

build_tvos_icon() {
  local out="$1" stage_app="$2" actool="" cand=""
  for cand in "${XCODE_DEVELOPER_DIR:-}/usr/bin/actool" "$ACTIVE_DEV_DIR/usr/bin/actool" "/Applications/Xcode.app/Contents/Developer/usr/bin/actool"; do
    [ -n "$cand" ] && [ -x "$cand" ] && { actool="$cand"; break; }
  done
  [ -n "$actool" ] && ensure_icon_gen || return 1

  local xc="$out/Assets.xcassets"
  local stack="$xc/App Icon.brandassets/App Icon.imagestack"
  local meta='{"info":{"author":"xcode","version":1}}'
  mkdir -p "$stack/Back.imagestacklayer/Content.imageset" "$stack/Front.imagestacklayer/Content.imageset"
  printf '%s\n' "$meta" > "$xc/Contents.json"
  printf '{"assets":[{"filename":"App Icon.imagestack","idiom":"tv","role":"primary-app-icon","size":"400x240"}],"info":{"author":"xcode","version":1}}\n' > "$xc/App Icon.brandassets/Contents.json"
  printf '{"info":{"author":"xcode","version":1},"layers":[{"filename":"Front.imagestacklayer"},{"filename":"Back.imagestacklayer"}]}\n' > "$stack/Contents.json"

  local layer cap dir
  for layer in back front; do
    cap="$(tr '[:lower:]' '[:upper:]' <<< "${layer:0:1}")${layer:1}"
    dir="$stack/${cap}.imagestacklayer"
    printf '%s\n' "$meta" > "$dir/Contents.json"
    "$WORK_DIR/gen_icon" --tv "$layer" "$dir/Content.imageset/${layer}-1x.png" 400 240
    "$WORK_DIR/gen_icon" --tv "$layer" "$dir/Content.imageset/${layer}-2x.png" 800 480
    printf '{"images":[{"filename":"%s-1x.png","idiom":"tv","scale":"1x"},{"filename":"%s-2x.png","idiom":"tv","scale":"2x"}],"info":{"author":"xcode","version":1}}\n' "$layer" "$layer" > "$dir/Content.imageset/Contents.json"
  done

  "$actool" --compile "$stage_app" --platform appletvos --target-device tv --minimum-deployment-target "$TVOS_MIN" \
    --app-icon "App Icon" --output-partial-info-plist "$out/icon-info.plist" "$xc" >/dev/null 2>&1 \
    && [ -f "$stage_app/Assets.car" ]
}

build_macos() {
  local mac_sdk="${MACOS_SDK:-}"
  if [ -z "$mac_sdk" ]; then
    mac_sdk="$(resolve_sdk macosx MacOSX MacOSX)" || {
      echo "ERROR: 未找到 macOS SDK（请检查 xcode-select / DEVELOPER_DIR）" >&2
      return 1
    }
  fi
  local mac_plugin
  mac_plugin="$(resolve_plugin_dir "$mac_sdk")"
  if [ -z "$mac_plugin" ] && [ -z "${MACOS_SDK:-}" ]; then
    local sdk_dir
    sdk_dir="$(dirname "$mac_sdk")"
    local cand
    for cand in "$sdk_dir"/MacOSX26*.sdk "$sdk_dir"/MacOSX15*.sdk; do
      if [ -d "$cand" ]; then
        mac_sdk="$cand"
        break
      fi
    done
  fi
  local plugin_args=()
  [ -n "$mac_plugin" ] && plugin_args=(-plugin-path "$mac_plugin")

  local go_arch="$MACOS_ARCH"
  local swift_arch="$MACOS_ARCH"
  case "$MACOS_ARCH" in
    x86_64|amd64) go_arch="amd64"; swift_arch="x86_64" ;;
    arm64) go_arch="arm64"; swift_arch="arm64" ;;
  esac

  echo "=== [macOS 1/3] 编译进程内 Go 核心 (-tags no_svr, arch=$swift_arch, min=$MACOS_MIN) ==="
  local out="$WORK_DIR/macos"
  local vendor="$WORK_DIR/vendor/macos"
  local stage_app="$WORK_DIR/Muziko.app"
  mkdir -p "$out" "$vendor" "$stage_app/Contents/MacOS" "$stage_app/Contents/Resources"

  local build_time
  build_time="$(date '+%Y-%m-%d %H:%M:%S')"
  (cd "$SERVER_DIR" && go generate ./web)
  (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=darwin GOARCH="$go_arch" \
    CC="clang -isysroot $mac_sdk -arch $swift_arch -mmacosx-version-min=$MACOS_MIN" \
    go build -tags no_svr -trimpath -buildmode=c-archive \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=$APP_VERSION' -X 'muziko/config.BuildTime=$build_time'" \
    -o "$vendor/libmuziko.a" ./cmd/muziko-capi)

  echo "=== [macOS 2/3] 编译链接单二进制 Muziko (SDK: $mac_sdk) ==="
  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -sdk "$mac_sdk" -target "${swift_arch}-apple-macosx${MACOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -emit-module -emit-module-path "$out/MuzikoCore.swiftmodule" \
    -emit-library -static -module-name MuzikoCore \
    -o "$out/libMuzikoCore.a" \
    "${CORE_SRCS[@]}"

  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip -sdk "$mac_sdk" -target "${swift_arch}-apple-macosx${MACOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -I "$out" "$out/libMuzikoCore.a" "$vendor/libmuziko.a" \
    -framework Security -framework CoreFoundation -framework AVFoundation -framework MediaPlayer -framework AppKit \
    -o "$stage_app/Contents/MacOS/Muziko" \
    "${APP_SRCS[@]}"
  strip -x "$stage_app/Contents/MacOS/Muziko"
  chmod +x "$stage_app/Contents/MacOS/Muziko"

  echo "=== [macOS 3/3] 生成纯矢量图标、写入元数据并签名 Muziko.app ==="
  local squircle="$WORK_DIR/AppIcon-1024.png"
  ensure_icon_gen "$mac_sdk"
  "$WORK_DIR/gen_icon" "$squircle" "$stage_app/Contents/Resources/AppIcon.icns"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$stage_app/Contents/Resources/AppIcon.icns" <<'PY'
import struct, sys, zlib
from collections import Counter

def opt_png(data):
    if data[:8] != b'\x89PNG\r\n\x1a\n': return data
    pos, idat, w, h, ct = 8, bytearray(), 0, 0, 0
    while pos < len(data):
        ln = struct.unpack('>I', data[pos:pos+4])[0]
        typ, chunk = data[pos+4:pos+8], data[pos+8:pos+8+ln]
        pos += 12 + ln
        if typ == b'IHDR': w, h, _, ct = struct.unpack('>IIBB', chunk[:10])
        elif typ == b'IDAT': idat.extend(chunk)
    if ct not in (2, 6) or w * h == 0: return data
    raw, bpp = zlib.decompress(bytes(idat)), (3 if ct == 2 else 4)
    stride, rows, prev, idx = w * bpp, [], bytearray(w * bpp), 0
    for _ in range(h):
        flt = raw[idx]; idx += 1
        row = bytearray(raw[idx:idx+stride]); idx += stride
        if flt == 1:
            for i in range(bpp, stride): row[i] = (row[i] + row[i-bpp]) & 0xff
        elif flt == 2:
            for i in range(stride): row[i] = (row[i] + prev[i]) & 0xff
        elif flt == 3:
            for i in range(stride):
                a = row[i-bpp] if i >= bpp else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 0xff
        elif flt == 4:
            for i in range(stride):
                a, b, c = (row[i-bpp] if i >= bpp else 0), prev[i], (prev[i-bpp] if i >= bpp else 0)
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                row[i] = (row[i] + (a if (pa <= pb and pa <= pc) else (b if pb <= pc else c))) & 0xff
        rows.append(bytes(row)); prev = row
    pixels = [(r[i], r[i+1], r[i+2], r[i+3] if bpp == 4 else 255) for r in rows for i in range(0, stride, bpp)]
    buckets = [list(Counter(pixels).items())]
    while len(buckets) < 256:
        bi_best, sc_best, ch_best = -1, -1.0, 0
        for bi, b in enumerate(buckets):
            if len(b) <= 1: continue
            pop = sum(cnt for _, cnt in b) ** 0.35
            for ch in range(4):
                vals = [c[0][ch] for c in b]
                sc = (max(vals) - min(vals)) * pop
                if sc > sc_best: bi_best, sc_best, ch_best = bi, sc, ch
        if bi_best < 0 or sc_best <= 0: break
        b = buckets.pop(bi_best); b.sort(key=lambda x: x[0][ch_best])
        half, acc, mid = sum(cnt for _, cnt in b) / 2, 0, 1
        for i, (_, cnt) in enumerate(b):
            acc += cnt
            if acc >= half: mid = max(1, min(len(b) - 1, i + 1)); break
        buckets.extend((b[:mid], b[mid:]))
    pal, cmap = [], {}
    for idx, b in enumerate(buckets):
        tot = sum(cnt for _, cnt in b)
        pal.append(tuple(int(round(sum(c[ch] * cnt for c, cnt in b) / tot)) for ch in range(4)))
        for c, _ in b: cmap[c] = idx
    buf = bytearray()
    for y in range(h):
        buf.append(0)
        off = y * w
        buf.extend(cmap[pixels[off + x]] for x in range(w))
    def mk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    out = b'\x89PNG\r\n\x1a\n' + mk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 3, 0, 0, 0)) + mk(b'PLTE', b''.join(bytes(c[:3]) for c in pal))
    if any(c[3] < 255 for c in pal): out += mk(b'tRNS', bytes(c[3] for c in pal))
    out += mk(b'IDAT', zlib.compress(bytes(buf), 9)) + mk(b'IEND', b'')
    return out if len(out) < len(data) else data

p = sys.argv[1]
raw = open(p, 'rb').read()
if raw[:4] == b'icns':
    pos, body = 8, bytearray()
    while pos + 8 <= len(raw):
        tag, ln = raw[pos:pos+4], struct.unpack('>I', raw[pos+4:pos+8])[0]
        chunk = opt_png(raw[pos+8:pos+ln])
        body += tag + struct.pack('>I', len(chunk) + 8) + chunk
        pos += ln
    open(p, 'wb').write(b'icns' + struct.pack('>I', len(body) + 8) + body)
PY
  fi

  printf 'APPL????' > "$stage_app/Contents/PkgInfo"
  cat > "$stage_app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key>
  <array><string>zh_CN</string><string>en</string></array>
  <key>CFBundleDisplayName</key><string>众乐乐</string>
  <key>CFBundleExecutable</key><string>Muziko</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>me.muziko.macos</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Muziko</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION#[vV]}</string>
  <key>CFBundleVersion</key><string>${APP_BUILD}</string>
  <key>MuzikoBuildTime</key><string>${build_time}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>LSMinimumSystemVersion</key><string>${MACOS_MIN}</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>muziko</string></array></dict></array>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST

  # 校验 Mach-O 架构与最低 macOS 版本
  local macho_bin="$stage_app/Contents/MacOS/Muziko"
  local macho_arch
  macho_arch="$(lipo -info "$macho_bin" 2>/dev/null || true)"
  if [[ "$macho_arch" != *"$swift_arch"* ]]; then
    echo "ERROR: macOS Mach-O 架构校验失败（期望 ${swift_arch}，实际: ${macho_arch}）" >&2
    return 1
  fi
  local macho_minos
  macho_minos="$(otool -l "$macho_bin" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f && /minos/{v=$2; f=0} END{print v}')"
  if [ -n "$macho_minos" ] && [ "$macho_minos" != "$MACOS_MIN" ]; then
    echo "ERROR: macOS Mach-O minos 校验失败（期望 ${MACOS_MIN}，实际: ${macho_minos}）" >&2
    return 1
  fi

  local sign_id="${CODESIGN_IDENTITY:--}"
  local sign_label="ad-hoc(仅本机自测)"
  local notary_label="not-run(未提供 Developer ID 证书)"
  local notary_profile="${MACOS_NOTARY_PROFILE:-}"
  local register_ls="${MACOS_REGISTER_LS:-auto}"

  xattr -cr "$stage_app" 2>/dev/null || true
  if [ "$sign_id" != "-" ]; then
    sign_label="signed($sign_id)"
    codesign --force --options runtime --timestamp --sign "$sign_id" "$stage_app"
    notary_label="not-run(未提供 MACOS_NOTARY_PROFILE)"
  else
    codesign --force --sign "-" "$stage_app"
  fi
  codesign --verify --strict --verbose=2 "$stage_app"

  local final_app="$DIST_DIR/Muziko.app"
  rm -rf "$final_app" "$DIST_DIR/Muziko-macOS.app"
  mv "$stage_app" "$final_app"
  xattr -cr "$final_app" 2>/dev/null || true
  touch "$final_app"

  if [ "$sign_id" != "-" ] && [ -n "$notary_profile" ]; then
    local notary_zip="$WORK_DIR/Muziko-notary.zip"
    ditto -c -k --keepParent "$final_app" "$notary_zip"
    xcrun notarytool submit "$notary_zip" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple "$final_app"
    xcrun stapler validate "$final_app"
    notary_label="notarized+stapled($notary_profile)"
  fi

  local ls_label="skipped"
  local resolved_dist
  resolved_dist="$(cd "$DIST_DIR" && pwd -P)"
  if [ "$register_ls" = "auto" ]; then
    case "$resolved_dist" in
      /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*)
        register_ls="0"
        ls_label="skipped(temp DIST_DIR)"
        ;;
      *)
        register_ls="1"
        ;;
    esac
  fi
  if [ "$register_ls" = "1" ] && [ -x "$LSREGISTER" ]; then
    "$LSREGISTER" -f "$final_app" >/dev/null 2>&1 || true
    ls_label="registered"
  fi

  local mac_zip="$DIST_DIR/Muziko-macOS-${MACOS_ARCH}.zip"
  rm -f "$mac_zip"
  ditto -c -k --keepParent "$final_app" "$mac_zip"

  local sz zip_sz
  sz="$(ls -lh "$final_app/Contents/MacOS/Muziko" | awk '{print $5}')"
  zip_sz="$(ls -lh "$mac_zip" | awk '{print $5}')"
  echo "=== [macOS 校验] arch=$MACOS_ARCH | min=$MACOS_MIN | ls=$ls_label | sign=$sign_label | notary=$notary_label ==="
  BUILD_SUMMARY+=("macOS | arch=$MACOS_ARCH | min=$MACOS_MIN | bin=$sz | zip=$zip_sz | ls=$ls_label | sign=$sign_label | notary=$notary_label | artifact=$mac_zip")
}

build_ios() {
  local ios_sdk
  ios_sdk="$(resolve_sdk iphoneos iPhoneOS iPhoneOS)" || {
    echo "ERROR: 未找到 iPhoneOS SDK（请使用完整 Xcode 或设置 XCODE_DEVELOPER_DIR）" >&2
    return 1
  }
  local ios_plugin
  ios_plugin="$(resolve_plugin_dir "$ios_sdk")"
  local ios_swift_lib
  ios_swift_lib="$(resolve_swift_lib_dir "$ios_sdk" iphoneos)"
  local plugin_args=()
  [ -n "$ios_plugin" ] && plugin_args=(-plugin-path "$ios_plugin")
  local lib_args=()
  [ -n "$ios_swift_lib" ] && lib_args=(-L "$ios_swift_lib")

  echo "=== [iOS 1/2] 编译进程内 Go 核心 (-tags no_svr, arm64, min=$IOS_MIN) ==="
  local vendor="$WORK_DIR/vendor/ios"
  mkdir -p "$vendor"
  local build_time
  build_time="$(date '+%Y-%m-%d %H:%M:%S')"
  (cd "$SERVER_DIR" && go generate ./web)
  (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
    CC="clang -isysroot $ios_sdk -arch arm64 -miphoneos-version-min=$IOS_MIN" \
    go build -tags no_svr -trimpath -buildmode=c-archive \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=$APP_VERSION' -X 'muziko/config.BuildTime=$build_time'" \
    -o "$vendor/libmuziko.a" ./cmd/muziko-capi)

  echo "=== [iOS 2/2] 编译链接 Muziko-iOS.app & .ipa (SDK: $ios_sdk) ==="
  local out="$WORK_DIR/ios"
  local stage_app="$WORK_DIR/Muziko-iOS.app"
  mkdir -p "$out" "$stage_app"
  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -sdk "$ios_sdk" -target "arm64-apple-ios${IOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    ${lib_args[@]+"${lib_args[@]}"} \
    -emit-module -emit-module-path "$out/MuzikoCore.swiftmodule" \
    -emit-library -static -module-name MuzikoCore \
    -o "$out/libMuzikoCore.a" \
    "${CORE_SRCS[@]}"

  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip -sdk "$ios_sdk" -target "arm64-apple-ios${IOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -I "$out" -L "$out" ${lib_args[@]+"${lib_args[@]}"} \
    "$out/libMuzikoCore.a" "$vendor/libmuziko.a" \
    -framework Security -framework CoreFoundation -framework AVFoundation -framework MediaPlayer -framework UIKit \
    -o "$stage_app/Muziko" \
    "${APP_SRCS[@]}"
  strip -x "$stage_app/Muziko"

  local icon_src="$SERVER_DIR/web/icon-512.png"
  if [ -f "$icon_src" ]; then
    sips -s format png -z 120 120 "$icon_src" --out "$stage_app/AppIcon60x60@2x.png" >/dev/null
    sips -s format png -z 180 180 "$icon_src" --out "$stage_app/AppIcon60x60@3x.png" >/dev/null
    sips -s format png -z 152 152 "$icon_src" --out "$stage_app/AppIcon76x76@2x~ipad.png" >/dev/null
    sips -s format png -z 167 167 "$icon_src" --out "$stage_app/AppIcon83.5x83.5@2x~ipad.png" >/dev/null
  fi
  local ios_bundle_id="${IOS_BUNDLE_ID:-me.muziko.ios}"
  local ios_export_mode="${IOS_EXPORT_MODE:-auto}"
  local ios_profile="${IOS_PROVISIONING_PROFILE:-}"
  local ios_entitlements="${IOS_ENTITLEMENTS:-}"
  local ios_expected_team="${IOS_TEAM_ID:-}"

  cat > "$stage_app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key>
  <array><string>zh_CN</string><string>en</string></array>
  <key>CFBundleDisplayName</key><string>众乐乐</string>
  <key>CFBundleExecutable</key><string>Muziko</string>
  <key>CFBundleIcons</key>
  <dict>
    <key>CFBundlePrimaryIcon</key>
    <dict>
      <key>CFBundleIconFiles</key>
      <array><string>AppIcon60x60</string></array>
    </dict>
  </dict>
  <key>CFBundleIcons~ipad</key>
  <dict>
    <key>CFBundlePrimaryIcon</key>
    <dict>
      <key>CFBundleIconFiles</key>
      <array><string>AppIcon76x76</string><string>AppIcon83.5x83.5</string></array>
    </dict>
  </dict>
  <key>CFBundleIdentifier</key><string>${ios_bundle_id}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Muziko</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION#[vV]}</string>
  <key>CFBundleVersion</key><string>${APP_BUILD}</string>
  <key>MuzikoBuildTime</key><string>${build_time}</string>
  <key>LSRequiresIPhoneOS</key><true/>
  <key>MinimumOSVersion</key><string>${IOS_MIN}</string>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UISupportedInterfaceOrientations</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UISupportedInterfaceOrientations~ipad</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationPortraitUpsideDown</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
  <key>UIBackgroundModes</key><array><string>audio</string></array>
  <key>UIFileSharingEnabled</key><true/>
  <key>LSSupportsOpeningDocumentsInPlace</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Audio</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.audio</string>
      </array>
    </dict>
  </array>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>muziko</string></array></dict></array>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST

  # 校验 Mach-O 架构与最低系统版本（iOS arm64 / minos）
  local macho_bin="$stage_app/Muziko"
  local macho_arch
  macho_arch="$(lipo -info "$macho_bin" 2>/dev/null || true)"
  if [[ "$macho_arch" != *"arm64"* ]]; then
    echo "ERROR: iOS Mach-O 架构校验失败（期望 arm64，实际: ${macho_arch}）" >&2
    return 1
  fi
  local macho_minos
  macho_minos="$(otool -l "$macho_bin" 2>/dev/null | awk '/LC_BUILD_VERSION/{f=1} f && /minos/{v=$2; f=0} END{print v}')"
  if [ -n "$macho_minos" ] && [ "$macho_minos" != "$IOS_MIN" ]; then
    echo "ERROR: iOS Mach-O minos 校验失败（期望 ${IOS_MIN}，实际: ${macho_minos}）" >&2
    return 1
  fi

  # 明确区分未签分析用 IPA、设备安装 IPA 与分发 IPA
  if [ "$ios_export_mode" = "auto" ]; then
    if [ -n "$CODESIGN_IDENTITY" ] && [ -n "$ios_profile" ]; then
      if [[ "$CODESIGN_IDENTITY" == *"Distribution"* ]]; then
        ios_export_mode="distribution"
      else
        ios_export_mode="device"
      fi
    else
      ios_export_mode="unsigned"
    fi
  fi

  local sign_label="unsigned-analysis(不可真机安装/不可上架)"
  local ipa_name="Muziko-iOS-unsigned.ipa"
  local verified_team="none"
  local verified_profile="none"

  case "$ios_export_mode" in
    unsigned)
      if [ -n "$CODESIGN_IDENTITY" ] && [ -z "$ios_profile" ]; then
        echo "WARN: 已指定 CODESIGN_IDENTITY 但缺少 IOS_PROVISIONING_PROFILE，按未签分析产物输出（不宣称可真机安装）" >&2
      fi
      ;;
    device|distribution)
      if [ -z "$CODESIGN_IDENTITY" ] || [ -z "$ios_profile" ] || [ ! -f "$ios_profile" ]; then
        echo "ERROR: IOS_EXPORT_MODE=$ios_export_mode 需要同时提供有效的 CODESIGN_IDENTITY 与 IOS_PROVISIONING_PROFILE" >&2
        return 1
      fi
      local decoded_profile="$WORK_DIR/ios-profile.plist"
      local derived_entitlements="$WORK_DIR/ios-entitlements.plist"
      security cms -D -i "$ios_profile" > "$decoded_profile"
      local profile_team
      profile_team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$decoded_profile" 2>/dev/null || true)"
      local profile_app_id
      profile_app_id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$decoded_profile" 2>/dev/null || true)"
      local profile_get_task_allow
      profile_get_task_allow="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:get-task-allow' "$decoded_profile" 2>/dev/null || echo "")"

      if [ -z "$profile_team" ] || [ -z "$profile_app_id" ]; then
        echo "ERROR: Provisioning Profile 缺少 TeamIdentifier 或 application-identifier" >&2
        return 1
      fi
      if [ -n "$ios_expected_team" ] && [ "$profile_team" != "$ios_expected_team" ]; then
        echo "ERROR: Team ID 不匹配（期望 ${ios_expected_team}，profile 为 ${profile_team}）" >&2
        return 1
      fi
      local expected_app_id="${profile_team}.${ios_bundle_id}"
      local wildcard_app_id="${profile_team}.*"
      if [ "$profile_app_id" != "$expected_app_id" ] && [ "$profile_app_id" != "$wildcard_app_id" ]; then
        echo "ERROR: Bundle ID 与 Profile 不匹配（应用为 ${expected_app_id}，profile 为 ${profile_app_id}）" >&2
        return 1
      fi
      if [ "$ios_export_mode" = "distribution" ] && [ "$profile_get_task_allow" = "true" ]; then
        echo "ERROR: 分发模式禁止使用 get-task-allow=true 的开发描述文件" >&2
        return 1
      fi

      cp "$ios_profile" "$stage_app/embedded.mobileprovision"
      if [ -n "$ios_entitlements" ] && [ -f "$ios_entitlements" ]; then
        cp "$ios_entitlements" "$derived_entitlements"
      else
        plutil -extract Entitlements xml1 -o "$derived_entitlements" "$decoded_profile"
      fi

      xattr -cr "$stage_app" 2>/dev/null || true
      codesign --force --sign "$CODESIGN_IDENTITY" --entitlements "$derived_entitlements" "$stage_app"
      codesign --verify --strict --verbose=2 "$stage_app"
      local signed_team
      signed_team="$(codesign -dv "$stage_app" 2>&1 | awk -F= '/^TeamIdentifier=/{v=$2} END{print v}')"
      if [ -n "$signed_team" ] && [ "$signed_team" != "$profile_team" ]; then
        echo "ERROR: 签名证书 TeamIdentifier($signed_team) 与 Profile TeamIdentifier($profile_team) 不一致" >&2
        return 1
      fi
      verified_team="$profile_team"
      verified_profile="$(basename "$ios_profile")"
      if [ "$ios_export_mode" = "distribution" ]; then
        sign_label="distribution(team=$verified_team)"
        ipa_name="Muziko-iOS-distribution.ipa"
      else
        sign_label="device-install(team=$verified_team)"
        ipa_name="Muziko-iOS-device.ipa"
      fi
      ;;
    *)
      echo "ERROR: 无效的 IOS_EXPORT_MODE=${ios_export_mode}（仅支持 auto|unsigned|device|distribution）" >&2
      return 1
      ;;
  esac

  local final_app="$DIST_DIR/Muziko-iOS.app"
  rm -rf "$final_app"
  mv "$stage_app" "$final_app"

  local payload="$WORK_DIR/Payload"
  rm -rf "$payload"
  mkdir -p "$payload"
  cp -R "$final_app" "$payload/Muziko.app"
  rm -f "$DIST_DIR/$ipa_name"
  (cd "$WORK_DIR" && zip -qr "$DIST_DIR/$ipa_name" Payload)
  local sz
  sz="$(ls -lh "$DIST_DIR/$ipa_name" | awk '{print $5}')"
  echo "=== [iOS 校验] mode=$ios_export_mode | bundle=$ios_bundle_id | team=$verified_team | profile=$verified_profile | min=$IOS_MIN | arch=arm64 ==="
  BUILD_SUMMARY+=("iOS/iPadOS | mode=$ios_export_mode | arch=arm64 | min=$IOS_MIN | ipa=$sz | sign=$sign_label | artifact=$DIST_DIR/$ipa_name")
}

build_tvos() {
  local tv_sdk
  tv_sdk="$(resolve_sdk appletvos AppleTVOS AppleTVOS)" || {
    echo "ERROR: 未找到 AppleTVOS SDK（请使用完整 Xcode 或设置 XCODE_DEVELOPER_DIR）" >&2
    return 1
  }
  local tv_plugin
  tv_plugin="$(resolve_plugin_dir "$tv_sdk")"
  local tv_swift_lib
  tv_swift_lib="$(resolve_swift_lib_dir "$tv_sdk" appletvos)"
  local plugin_args=()
  [ -n "$tv_plugin" ] && plugin_args=(-plugin-path "$tv_plugin")
  local lib_args=()
  [ -n "$tv_swift_lib" ] && lib_args=(-L "$tv_swift_lib")

  echo "=== [tvOS 1/2] 编译进程内 Go 核心 (-tags no_svr, arm64, min=$TVOS_MIN) ==="
  local vendor="$WORK_DIR/vendor/tvos"
  mkdir -p "$vendor"
  local build_time
  build_time="$(date '+%Y-%m-%d %H:%M:%S')"
  (cd "$SERVER_DIR" && go generate ./web)
  (cd "$SERVER_DIR" && CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
    CC="clang -isysroot $tv_sdk -arch arm64 -mtvos-version-min=$TVOS_MIN" \
    go build -tags no_svr -trimpath -buildmode=c-archive \
    -ldflags="-s -w -buildid= -X 'muziko/config.Version=$APP_VERSION' -X 'muziko/config.BuildTime=$build_time'" \
    -o "$vendor/libmuziko.a" ./cmd/muziko-capi)

  echo "=== [tvOS 2/2] 编译链接 Muziko-tvOS.app & .ipa (SDK: $tv_sdk) ==="
  local out="$WORK_DIR/tvos"
  local stage_app="$WORK_DIR/Muziko-tvOS.app"
  mkdir -p "$out" "$stage_app"
  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -sdk "$tv_sdk" -target "arm64-apple-tvos${TVOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    ${lib_args[@]+"${lib_args[@]}"} \
    -emit-module -emit-module-path "$out/MuzikoCore.swiftmodule" \
    -emit-library -static -module-name MuzikoCore \
    -o "$out/libMuzikoCore.a" \
    "${CORE_SRCS[@]}"

  "$SWIFTC" -swift-version 6 -O -whole-module-optimization -Xlinker -dead_strip -sdk "$tv_sdk" -target "arm64-apple-tvos${TVOS_MIN}" \
    ${plugin_args[@]+"${plugin_args[@]}"} \
    -I "$out" -L "$out" ${lib_args[@]+"${lib_args[@]}"} \
    "$out/libMuzikoCore.a" "$vendor/libmuziko.a" \
    -framework Security -framework CoreFoundation -framework AVFoundation -framework MediaPlayer -framework UIKit \
    -o "$stage_app/MuzikoTV" \
    "${APP_SRCS[@]}"
  strip -x "$stage_app/MuzikoTV"

  local tv_icon_key=""
  if build_tvos_icon "$out" "$stage_app"; then
    tv_icon_key='  <key>CFBundleIconName</key><string>App Icon</string>
  <key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><string>App Icon</string></dict>'
  fi

  cat > "$stage_app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key>
  <array><string>zh_CN</string><string>en</string></array>
  <key>CFBundleDisplayName</key><string>众乐乐</string>
  <key>CFBundleExecutable</key><string>MuzikoTV</string>
  <key>CFBundleIdentifier</key><string>me.muziko.tvos</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Muziko</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${APP_VERSION#[vV]}</string>
  <key>CFBundleVersion</key><string>${APP_BUILD}</string>
  <key>MuzikoBuildTime</key><string>${build_time}</string>
  <key>MinimumOSVersion</key><string>${TVOS_MIN}</string>
  <key>UIDeviceFamily</key><array><integer>3</integer></array>
  <key>UIBackgroundModes</key><array><string>audio</string></array>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
${tv_icon_key}
</dict>
</plist>
PLIST

  local sign_label="unsigned"
  local ipa_name="Muziko-tvOS-unsigned.ipa"
  if [ -n "$CODESIGN_IDENTITY" ]; then
    codesign --force --sign "$CODESIGN_IDENTITY" "$stage_app"
    codesign --verify --strict "$stage_app"
    sign_label="signed($CODESIGN_IDENTITY)"
    ipa_name="Muziko-tvOS.ipa"
  fi

  local final_app="$DIST_DIR/Muziko-tvOS.app"
  rm -rf "$final_app"
  mv "$stage_app" "$final_app"

  local payload="$WORK_DIR/Payload"
  rm -rf "$payload"
  mkdir -p "$payload"
  cp -R "$final_app" "$payload/MuzikoTV.app"
  rm -f "$DIST_DIR/$ipa_name"
  (cd "$WORK_DIR" && zip -qr "$DIST_DIR/$ipa_name" Payload)
  local sz
  sz="$(ls -lh "$DIST_DIR/$ipa_name" | awk '{print $5}')"
  BUILD_SUMMARY+=("tvOS | arch=arm64 | min=$TVOS_MIN | ipa=$sz | sign=$sign_label | artifact=$DIST_DIR/$ipa_name")
}

case "${1:-all}" in
  macos) build_macos ;;
  ios) build_ios ;;
  tvos) build_tvos ;;
  all) build_macos; build_ios; build_tvos ;;
  *) echo "Usage: [CODESIGN_IDENTITY=...] [XCODE_DEVELOPER_DIR=...] $0 [all|macos|ios|tvos]" >&2; exit 2 ;;
esac

echo "=== Apple 发布构建汇总 ==="
for line in "${BUILD_SUMMARY[@]}"; do
  echo "  $line"
done
