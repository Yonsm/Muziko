#!/usr/bin/env bash
set -euo pipefail

# Muziko Apple 系统级自适应 AppIcon 生成器（供 apple/build.sh 与 Xcode build-go-core.sh 共用）
# - 纯矢量 CoreGraphics 同源渲染浅色（瓷白）/ 深色（暗夜）/ 着色（高对比灰阶）三态图标
# - 若本机可用 Xcode actool，自动编译 Assets.car（支持 iOS 18+/26+ 与 macOS 26+ 深色/着色图标）
# - 无 actool 时自动降级输出 AppIcon.icns（macOS）与标准尺寸 PNG（iOS），保证 CLT 环境可构建
#
# 用法: gen-appicon.sh <macos|ios> <dest_res_dir> [min_os]

PLATFORM="${1:-}"
DEST_DIR="${2:-}"
MIN_OS="${3:-}"

case "$PLATFORM" in
  macos) MIN_OS="${MIN_OS:-14.0}" ;;
  ios)   MIN_OS="${MIN_OS:-16.0}" ;;
  *) echo "Usage: $0 <macos|ios> <dest_res_dir> [min_os]" >&2; exit 2 ;;
esac
[ -n "$DEST_DIR" ] || { echo "Usage: $0 <macos|ios> <dest_res_dir> [min_os]" >&2; exit 2; }

mkdir -p "$DEST_DIR"
ACTIVE_DEV_DIR="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"

resolve_swiftc() {
  local found=""
  if found="$(xcrun --find swiftc 2>/dev/null)" && [ -x "$found" ]; then echo "$found"; return 0; fi
  command -v swiftc 2>/dev/null
}

resolve_host_sdk() {
  local p=""
  [ -n "${MACOS_SDK:-}" ] && [ -d "${MACOS_SDK}" ] && { echo "$MACOS_SDK"; return 0; }
  if p="$(xcrun --show-sdk-path --sdk macosx 2>/dev/null)" && [ -d "$p" ]; then echo "$p"; return 0; fi
  local dev
  for dev in "${XCODE_DEVELOPER_DIR:-}" "$ACTIVE_DEV_DIR" /Applications/Xcode.app/Contents/Developer; do
    [ -n "$dev" ] && [ -d "$dev/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ] && {
      echo "$dev/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"; return 0
    }
  done
  return 1
}

resolve_actool_dev() {
  local dev
  for dev in "${XCODE_DEVELOPER_DIR:-}" "$ACTIVE_DEV_DIR" /Applications/Xcode.app/Contents/Developer; do
    [ -n "$dev" ] && [ -x "$dev/usr/bin/actool" ] && { echo "$dev"; return 0; }
  done
  return 1
}

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/muziko-icon.XXXXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT

cat > "$WORK_DIR/gen_icon.swift" <<'SWIFT'
import AppKit
import Foundation

enum Appearance: String, CaseIterable {
    case light, dark, tinted
}

func renderPNG(px: Int, hasAlpha: Bool = true, draw: (CGContext, CGRect) -> Void) -> Data {
    let cs = CGColorSpaceCreateDeviceRGB()
    let alphaInfo: CGImageAlphaInfo = hasAlpha ? .premultipliedLast : .noneSkipLast
    guard let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: alphaInfo.rawValue
    ) else { exit(1) }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    draw(ctx, CGRect(x: 0, y: 0, width: px, height: px))
    guard let cgImg = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: cgImg).representation(using: .png, properties: [:])
    else { exit(1) }
    return png
}

func scalePNG(from cgImg: CGImage, px: Int, hasAlpha: Bool = true) -> Data {
    renderPNG(px: px, hasAlpha: hasAlpha) { ctx, bounds in
        ctx.draw(cgImg, in: bounds)
    }
}

func cgImage(from pngData: Data) -> CGImage {
    guard let rep = NSBitmapImageRep(data: pngData), let cg = rep.cgImage else { exit(1) }
    return cg
}

/// 苹果连续曲率超椭圆（Continuous Squircle，近似 macOS HIG 图标轮廓）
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

/// 精修「众乐乐」纯矢量三音符路径（基于 64×64 坐标系；CoreGraphics Y 轴向上）
func muzikoNotesPath(in rect: CGRect) -> CGPath {
    let s = min(rect.width, rect.height) / 64.0
    let ox = rect.minX + (rect.width - 64.0 * s) * 0.5
    let oy = rect.minY + (rect.height - 64.0 * s) * 0.5
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: ox + x * s, y: oy + (64.0 - y) * s)
    }

    let p = CGMutablePath()
    p.move(to: pt(36.35, 23.1))
    p.addLine(to: pt(36.35, 14.8))
    p.addCurve(to: pt(43.28, 17.46), control1: pt(38.63, 15.14), control2: pt(41.13, 16.14))
    p.addCurve(to: pt(44.5, 16.5), control1: pt(43.98, 17.88), control2: pt(44.72, 17.28))
    p.addCurve(to: pt(35.2, 8.35), control1: pt(43.35, 12.4), control2: pt(39.45, 9.5))
    p.addCurve(to: pt(33.15, 10.0), control1: pt(34.1, 8.05), control2: pt(33.15, 8.85))
    p.addLine(to: pt(33.15, 23.1))
    p.closeSubpath()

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

    let heads: [(CGFloat, CGFloat)] = [(31.2, 23.6), (20.6, 49.4), (42.6, 46.2)]
    let rx = 5.3 * s, ry = 3.9 * s
    for (cx, cy) in heads {
        let c = pt(cx, cy)
        let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: 19.0 * .pi / 180.0)
        p.addEllipse(in: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: t)
    }
    return p
}

func drawPlateAndNotes(ctx: CGContext, rect: CGRect, appearance: Appearance, noteInsetRatio: CGFloat) {
    let cs = CGColorSpaceCreateDeviceRGB()
    let (bg, glowAlpha, noteTop, noteMid, noteBot, shadow): ([[CGFloat]], CGFloat, [CGFloat], [CGFloat], [CGFloat], [CGFloat]) = {
        switch appearance {
        case .light:
            return (
                [[1.0, 1.0, 1.0, 1.0], [0.988, 0.986, 0.992, 1.0], [0.945, 0.938, 0.955, 1.0]],
                0.85, [1.0, 0.275, 0.375, 1], [0.980, 0.137, 0.231, 1], [0.845, 0.062, 0.180, 1], [0.98, 0.137, 0.231, 0.22]
            )
        case .dark:
            return (
                [[0.145, 0.145, 0.176, 1.0], [0.082, 0.082, 0.098, 1.0], [0.039, 0.039, 0.047, 1.0]],
                0.09, [1.0, 0.325, 0.425, 1], [0.980, 0.176, 0.282, 1], [0.875, 0.102, 0.212, 1], [0.98, 0.176, 0.282, 0.32]
            )
        case .tinted:
            return (
                [[0.115, 0.115, 0.125, 1.0], [0.075, 0.075, 0.082, 1.0], [0.045, 0.045, 0.050, 1.0]],
                0.06, [1.0, 1.0, 1.0, 1], [0.955, 0.955, 0.965, 1], [0.870, 0.870, 0.890, 1], [0, 0, 0, 0.35]
            )
        }
    }()

    let bgGrad = CGGradient(colorsSpace: cs, colors: bg.map { CGColor(colorSpace: cs, components: $0)! } as CFArray, locations: [0.0, 0.56, 1.0])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])

    let glowGrad = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, glowAlpha])!,
        CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.0])!
    ] as CFArray, locations: [0.0, 1.0])!
    let glowCenter = CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.14)
    ctx.drawRadialGradient(glowGrad, startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: rect.width * 0.58, options: [])

    let noteRect = rect.insetBy(dx: rect.width * noteInsetRatio, dy: rect.height * noteInsetRatio)
    let notes = muzikoNotesPath(in: noteRect)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -noteRect.height * 0.025), blur: rect.width * 0.026, color: CGColor(colorSpace: cs, components: shadow)!)
    ctx.addPath(notes)
    ctx.setFillColor(CGColor(colorSpace: cs, components: noteMid)!)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(notes)
    ctx.clip()
    let ng = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: noteTop)!,
        CGColor(colorSpace: cs, components: noteMid)!,
        CGColor(colorSpace: cs, components: noteBot)!
    ] as CFArray, locations: [0, 0.52, 1])!
    ctx.drawLinearGradient(ng, start: CGPoint(x: noteRect.midX - noteRect.width * 0.12, y: noteRect.maxY), end: CGPoint(x: noteRect.midX + noteRect.width * 0.12, y: noteRect.minY), options: [])
    ctx.restoreGState()
}

func renderMacSquircle(px: Int, appearance: Appearance) -> Data {
    renderPNG(px: px) { ctx, bounds in
        let cs = CGColorSpaceCreateDeviceRGB()
        let scale = CGFloat(px) / 1024.0
        let rect = bounds.insetBy(dx: 100.0 * scale, dy: 100.0 * scale)
        let squircle = continuousSquircle(in: rect, cornerRadius: rect.width * 0.225)
        let shadowFill: [CGFloat] = appearance == .light ? [1, 1, 1, 1] : [0.05, 0.05, 0.06, 1]

        for (dy, blur, alpha) in [(-16.0, 30.0, appearance == .light ? 0.20 : 0.38), (-4.0, 8.0, appearance == .light ? 0.10 : 0.22)] {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: CGFloat(dy) * scale), blur: CGFloat(blur) * scale, color: CGColor(colorSpace: cs, components: [0, 0, 0, CGFloat(alpha)])!)
            ctx.addPath(squircle)
            ctx.setFillColor(CGColor(colorSpace: cs, components: shadowFill)!)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        drawPlateAndNotes(ctx: ctx, rect: rect, appearance: appearance, noteInsetRatio: 0.06)
        let innerInset = 1.5 * scale
        ctx.addPath(continuousSquircle(in: rect.insetBy(dx: innerInset, dy: innerInset), cornerRadius: (rect.width - innerInset * 2) * 0.225))
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1, 1, 1, appearance == .light ? 0.92 : 0.14])!)
        ctx.setLineWidth(max(1.0, 3.0 * scale))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.addPath(squircle)
        ctx.setStrokeColor(CGColor(colorSpace: cs, components: appearance == .light ? [0, 0, 0, 0.065] : [1, 1, 1, 0.08])!)
        ctx.setLineWidth(max(1.0, 2.0 * scale))
        ctx.strokePath()
    }
}

func makeScaledSet(masterData: Data) -> [Int: Data] {
    let cgImg = cgImage(from: masterData)
    var out: [Int: Data] = [1024: masterData]
    for sz in [16, 32, 64, 128, 256, 512] {
        out[sz] = scalePNG(from: cgImg, px: sz)
    }
    return out
}

func writeICNS(scaled: [Int: Data], to path: String) throws {
    let chunks: [(String, Int)] = [
        ("icp4", 16), ("icp5", 32), ("icp6", 64),
        ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
        ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)
    ]
    var body = Data()
    for (tag, sz) in chunks {
        guard let png = scaled[sz] else { exit(1) }
        body.append(contentsOf: tag.utf8)
        var len = UInt32(png.count + 8).bigEndian
        body.append(Data(bytes: &len, count: 4))
        body.append(png)
    }
    var icns = Data("icns".utf8)
    var total = UInt32(body.count + 8).bigEndian
    icns.append(Data(bytes: &total, count: 4))
    icns.append(body)
    try icns.write(to: URL(fileURLWithPath: path))
}

let args = CommandLine.arguments
guard args.count >= 4 else { exit(2) }
let mode = args[1]
let destDir = URL(fileURLWithPath: args[2], isDirectory: true)
let iconsetDir = args[3].isEmpty ? nil : URL(fileURLWithPath: args[3], isDirectory: true)

if mode == "macos" {
    let lightSet = makeScaledSet(masterData: renderMacSquircle(px: 1024, appearance: .light))
    try writeICNS(scaled: lightSet, to: destDir.appendingPathComponent("AppIcon.icns").path)
    if let dir = iconsetDir {
        for app in Appearance.allCases {
            let set = (app == .light) ? lightSet : makeScaledSet(masterData: renderMacSquircle(px: 1024, appearance: app))
            for (sz, png) in set {
                try png.write(to: dir.appendingPathComponent("mac-\(app.rawValue)-\(sz).png"))
            }
        }
    }
} else if mode == "ios" {
    // iOS AppIcon 必须为不透明 RGB（无 Alpha 通道），满足 App Store ITMS-90717 校验
    let light1024 = renderPNG(px: 1024, hasAlpha: false) { drawPlateAndNotes(ctx: $0, rect: $1, appearance: .light, noteInsetRatio: 0.085) }
    let lightCG = cgImage(from: light1024)
    for (name, sz) in [
        ("AppIcon60x60@2x.png", 120), ("AppIcon60x60@3x.png", 180),
        ("AppIcon76x76@2x~ipad.png", 152), ("AppIcon83.5x83.5@2x~ipad.png", 167)
    ] {
        try scalePNG(from: lightCG, px: sz, hasAlpha: false).write(to: destDir.appendingPathComponent(name))
    }
    if let dir = iconsetDir {
        try light1024.write(to: dir.appendingPathComponent("AppIcon-light.png"))
        for app in [Appearance.dark, Appearance.tinted] {
            let data = renderPNG(px: 1024, hasAlpha: false) { drawPlateAndNotes(ctx: $0, rect: $1, appearance: app, noteInsetRatio: 0.085) }
            try data.write(to: dir.appendingPathComponent("AppIcon-\(app.rawValue).png"))
        }
    }
} else {
    exit(2)
}
SWIFT

SWIFTC="$(resolve_swiftc)" || { echo "ERROR: 未找到 swiftc" >&2; exit 1; }
HOST_SDK="$(resolve_host_sdk)" || { echo "ERROR: 未找到 macOS SDK" >&2; exit 1; }

# 按脚本哈希缓存已编译渲染器，避免增量构建重复编译；清除交叉构建环境变量防污染宿主机编译
CACHE_HASH="$(shasum -a 256 "$WORK_DIR/gen_icon.swift" | awk '{print substr($1,1,16)}')"
GEN_BIN="${TMPDIR:-/tmp}/muziko-gen-icon-${CACHE_HASH}"
if [ ! -x "$GEN_BIN" ]; then
  TMP_BIN="$WORK_DIR/gen_icon"
  env -u SDKROOT -u IPHONEOS_DEPLOYMENT_TARGET "$SWIFTC" -O -sdk "$HOST_SDK" -framework AppKit "$WORK_DIR/gen_icon.swift" -o "$TMP_BIN"
  mv -f "$TMP_BIN" "$GEN_BIN" 2>/dev/null || GEN_BIN="$TMP_BIN"
fi

optimize_icns() {
  local icns_path="$1"
  command -v python3 >/dev/null 2>&1 || return 0
  python3 - "$icns_path" <<'PY'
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
}

compile_actool() {
  local dev="$1" xcassets="$2" act_platform="$3" min_os="$4" out_dir="$5"
  local dev_args=(--target-device mac)
  [ "$act_platform" = "iphoneos" ] && dev_args=(--target-device iphone --target-device ipad)
  DEVELOPER_DIR="$dev" "$dev/usr/bin/actool" "$xcassets" \
    --compile "$out_dir" \
    --platform "$act_platform" \
    "${dev_args[@]}" \
    --minimum-deployment-target "$min_os" \
    --app-icon AppIcon \
    --output-partial-info-plist "$WORK_DIR/partial-info.plist" \
    --errors --warnings >/dev/null 2>&1
}

write_contents_json() {
  local plat="$1" with_appearances="$2" dest="$3"
  local entries=() app sz s2
  if [ "$plat" = "macos" ]; then
    local apps=(light)
    [ "$with_appearances" = "1" ] && apps=(light dark tinted)
    for app in "${apps[@]}"; do
      local extra=""
      [ "$app" != "light" ] && extra="\"appearances\":[{\"appearance\":\"luminosity\",\"value\":\"${app}\"}],"
      for sz in 16 32 128 256 512; do
        s2=$((sz * 2))
        entries+=("{${extra}\"filename\":\"mac-${app}-${sz}.png\",\"idiom\":\"mac\",\"scale\":\"1x\",\"size\":\"${sz}x${sz}\"}")
        entries+=("{${extra}\"filename\":\"mac-${app}-${s2}.png\",\"idiom\":\"mac\",\"scale\":\"2x\",\"size\":\"${sz}x${sz}\"}")
      done
    done
  else
    entries+=('{"filename":"AppIcon-light.png","idiom":"universal","platform":"ios","size":"1024x1024"}')
    if [ "$with_appearances" = "1" ]; then
      entries+=('{"appearances":[{"appearance":"luminosity","value":"dark"}],"filename":"AppIcon-dark.png","idiom":"universal","platform":"ios","size":"1024x1024"}')
      entries+=('{"appearances":[{"appearance":"luminosity","value":"tinted"}],"filename":"AppIcon-tinted.png","idiom":"universal","platform":"ios","size":"1024x1024"}')
    fi
  fi
  local IFS=,
  printf '{"images":[%s],"info":{"author":"xcode","version":1}}\n' "${entries[*]}" > "$dest"
}

ACTOOL_DEV="$(resolve_actool_dev || true)"
APPICONSET=""
if [ -n "$ACTOOL_DEV" ]; then
  APPICONSET="$WORK_DIR/Assets.xcassets/AppIcon.appiconset"
  mkdir -p "$APPICONSET"
  printf '{"info":{"author":"xcode","version":1}}\n' > "$WORK_DIR/Assets.xcassets/Contents.json"
fi

"$GEN_BIN" "$PLATFORM" "$DEST_DIR" "$APPICONSET"
[ "$PLATFORM" = "macos" ] && optimize_icns "$DEST_DIR/AppIcon.icns"

if [ -n "$ACTOOL_DEV" ]; then
  ACT_PLAT=$([ "$PLATFORM" = "macos" ] && echo macosx || echo iphoneos)
  CAR_OUT="$WORK_DIR/car"
  mkdir -p "$CAR_OUT"
  write_contents_json "$PLATFORM" 1 "$APPICONSET/Contents.json"
  if ! compile_actool "$ACTOOL_DEV" "$WORK_DIR/Assets.xcassets" "$ACT_PLAT" "$MIN_OS" "$CAR_OUT"; then
    rm -rf "$CAR_OUT" && mkdir -p "$CAR_OUT"
    write_contents_json "$PLATFORM" 0 "$APPICONSET/Contents.json"
    compile_actool "$ACTOOL_DEV" "$WORK_DIR/Assets.xcassets" "$ACT_PLAT" "$MIN_OS" "$CAR_OUT" || true
  fi
  [ -f "$CAR_OUT/Assets.car" ] && cp "$CAR_OUT/Assets.car" "$DEST_DIR/Assets.car"
fi
