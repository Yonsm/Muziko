#!/usr/bin/env bash
set -euo pipefail

# Muziko 确定性验证脚本（硬门禁，与 .github/workflows/check.yml 保持对齐）：
#   bash verify.sh                              # 默认：server（含 web 校验）+ hygiene
#   bash verify.sh all                          # 全量：server + hygiene + commits + 本机可用原生端编译
#   bash verify.sh commits [base_ref]           # 校验 <base_ref>..HEAD 单目录边界、中文格式与无 Co-Authored-By
#   bash verify.sh release [target_tag]         # 发版封板预检（版本号、工作区洁净度、CHANGELOG 版本段）
#   可用目标: all | server | hygiene | commits | release | android | apple | linux | windows

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/go/bin:/usr/local/bin:$PATH"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/muziko-verify.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

is_target() {
  [[ "$1" =~ ^(all|server|hygiene|commits|release|android|apple|linux|windows|-h|--help)$ ]]
}

TARGETS=()
COMMITS_BASE=""
RELEASE_TAG=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) sed -n '4,9p' "${BASH_SOURCE[0]}" | sed -E 's/^# ?//'; exit 0 ;;
    commits)
      TARGETS+=("commits")
      if [ "$#" -ge 2 ] && ! is_target "$2"; then
        COMMITS_BASE="$2"; shift
      fi
      ;;
    release)
      TARGETS+=("release")
      if [ "$#" -ge 2 ] && ! is_target "$2"; then
        RELEASE_TAG="$2"; shift
      fi
      ;;
    *) TARGETS+=("$1") ;;
  esac
  shift
done
[ "${#TARGETS[@]}" -eq 0 ] && TARGETS=("server" "hygiene")

step() { printf '\n==> %s\n' "$1"; }
skip() { printf '  [SKIP] %s\n' "$1"; }

check_server() {
  step "server: go generate / vet / test / build-tags / C-ABI"
  (
    cd "$ROOT_DIR/server"
    go generate ./web
    go vet ./...
    go vet -tags "no_web no_r1 no_mcp" ./...
    go test -race ./...
    go test -tags no_sources ./api
    go test -tags no_web ./api
    go build -tags no_store -o "$TMP_DIR/muziko" ./cmd/muziko
    CGO_ENABLED=1 go build -tags no_svr -buildmode=c-archive -o "$TMP_DIR/libmuziko.a" ./cmd/muziko-capi
    CGO_ENABLED=1 go build -tags no_store -buildmode=c-archive -o "$TMP_DIR/libmuziko_svr.a" ./cmd/muziko-capi
  )

  step "web & sources: 校验 sources.json、sw.js 与内嵌脚本严格模式"
  if command -v node >/dev/null 2>&1; then
    (
      cd "$ROOT_DIR/server"
      node -e "JSON.parse(require('node:fs').readFileSync('source/sources.json', 'utf8'))"
      node --check web/sw.js
      node <<'JS'
const fs = require('node:fs');
const vm = require('node:vm');
const zlib = require('node:zlib');
const html = zlib.gunzipSync(fs.readFileSync('web/index.htm.gz')).toString('utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/gi)];
if (!scripts.length) throw Error('No inline player script found');
for (const [, source] of scripts) new vm.Script(source);
if (!scripts[scripts.length - 1][1].includes("'use strict'")) {
  throw Error('Main inline script must enable strict mode');
}
JS
    )
  elif [ "${CI:-}" = "true" ]; then
    echo "ERROR: CI 环境缺少 node，无法校验 JS 与 sources.json" >&2
    return 1
  else
    if command -v python3 >/dev/null 2>&1; then
      (
        cd "$ROOT_DIR/server"
        python3 - <<'PY'
import gzip, json, pathlib, re
json.loads(pathlib.Path("source/sources.json").read_text(encoding="utf-8"))
html = gzip.decompress(pathlib.Path("web/index.htm.gz").read_bytes()).decode("utf-8")
scripts = re.findall(r"<script>([\s\S]*?)</script>", html, re.I)
assert scripts, "No inline player script found"
assert "'use strict'" in scripts[-1], "Main inline script must enable strict mode"
PY
      )
    fi
    skip "本机未安装 node，已用 python3 校验 sources.json 与严格模式（JS 语法树由 CI check.yml 覆盖）"
  fi
}

check_hygiene() {
  step "hygiene: 敏感信息与本机状态扫描"
  git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { skip "非 Git 仓库"; return 0; }
  local fail=0 tracked
  tracked="$(git -C "$ROOT_DIR" -c core.quotepath=false ls-files | grep -E '(^|/)\.env$|muziko\.(vip|remote)$|ssl\.key$|\.(keystore|jks|p12|mobileprovision)$' || true)"
  if [ -n "$tracked" ]; then
    echo "ERROR: 以下敏感或本机文件已被 Git 跟踪，严禁入库：" >&2
    printf '  %s\n' "$tracked" >&2
    fail=1
  fi
  if git -C "$ROOT_DIR" grep -nE 'DEVELOPMENT_TEAM\s*=\s*"?[A-Z0-9]{6,}' -- apple/ >/dev/null 2>&1; then
    echo "ERROR: apple/ 中检出非空 DEVELOPMENT_TEAM，请清理后再提交：" >&2
    git -C "$ROOT_DIR" grep -nE 'DEVELOPMENT_TEAM\s*=\s*"?[A-Z0-9]{6,}' -- apple/ >&2 || true
    fail=1
  fi
  return "$fail"
}

classify_module() {
  case "$1" in
    server/web/*) echo "web" ;;
    server/*) echo "server" ;;
    android/*) echo "android" ;;
    apple/*) echo "apple" ;;
    linux/*) echo "linux" ;;
    windows/*) echo "windows" ;;
    docs/*|README.md|CHANGELOG.md|DISCLAIMER.md) echo "docs" ;;
    *) echo "meta" ;;
  esac
}

check_commits() {
  step "commits: 单目录提交边界与提交信息格式校验"
  git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { skip "非 Git 仓库"; return 0; }
  local base="${1:-}"
  if [ -n "$base" ]; then
    git -C "$ROOT_DIR" rev-parse --verify --quiet "${base}^{commit}" >/dev/null || {
      echo "ERROR: 无效的基线引用: ${base}" >&2
      return 1
    }
  else
    base="$(git -C "$ROOT_DIR" describe --tags --abbrev=0 2>/dev/null || true)"
  fi
  local range="HEAD"
  [ -n "$base" ] && range="${base}..HEAD"

  local revs
  revs="$(git -C "$ROOT_DIR" rev-list --no-merges "$range" 2>/dev/null || true)"
  if [ -z "$revs" ]; then
    echo "  区间 ${range} 无待检非合并提交"
    return 0
  fi

  local fail=0 count=0 sha subj body mods m f has_readme has_code mod_count
  local type_re='^(功能|修复|重构|优化|性能|风格|构建|文档|测试|杂项|集成)：.+'
  for sha in $revs; do
    count=$((count + 1))
    subj="$(git -C "$ROOT_DIR" show -s --format='%s' "$sha")"
    body="$(git -C "$ROOT_DIR" show -s --format='%B' "$sha")"
    if ! [[ "$subj" =~ $type_re ]]; then
      echo "ERROR: ${sha:0:8} 提交首行不合规范（须为 <类型>：<描述>）: $subj" >&2
      fail=1
    fi
    if printf '%s\n' "$body" | grep -qi '^Co-Authored-By:'; then
      echo "ERROR: ${sha:0:8} 禁止包含 Co-Authored-By 行" >&2
      fail=1
    fi

    mods=""; mod_count=0; has_readme=0; has_code=0
    while IFS= read -r f; do
      [ -z "$f" ] && continue
      m="$(classify_module "$f")"
      case " $mods " in
        *" $m "*) ;;
        *) mods="${mods:+$mods }$m"; mod_count=$((mod_count + 1)) ;;
      esac
      case "$f" in
        android/README.md|apple/README.md|linux/README.md|windows/README.md) has_readme=1 ;;
        android/*|apple/*|linux/*|windows/*) has_code=1 ;;
      esac
    done < <(git -C "$ROOT_DIR" -c core.quotepath=false diff-tree --root --no-commit-id --name-only -r "$sha")

    if [ "$mod_count" -gt 1 ]; then
      echo "ERROR: ${sha:0:8} 跨越多个模块 [${mods}]: $subj" >&2
      fail=1
    elif [ "$has_readme" -eq 1 ] && [ "$has_code" -eq 1 ]; then
      echo "WARN: ${sha:0:8} 同笔提交混改平台 README.md 与代码: $subj" >&2
    fi
  done
  [ "$fail" -eq 0 ] && echo "  已通过 ${count} 笔提交校验（范围: ${range}）"
  return "$fail"
}

check_release() {
  step "release: 发版封板预检（version.sh / 工作区 / CHANGELOG）"
  local tag="${1:-}"
  local ver code
  ver="$(bash "$ROOT_DIR/version.sh" "$tag")"
  code="$(bash "$ROOT_DIR/version.sh" --code "$ver")"
  echo "  version=${ver} | build_code=${code}"

  if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if [ -n "$(git -C "$ROOT_DIR" status --porcelain)" ]; then
      echo "ERROR: 工作区存在未提交改动，封板前请先收口" >&2
      return 1
    fi
  fi

  if [ -n "$tag" ]; then
    [ -f "$ROOT_DIR/CHANGELOG.md" ] || { echo "ERROR: 缺少 CHANGELOG.md" >&2; return 1; }
    local clean="${tag#[vV]}"
    local clean_re="${clean//./\\.}"
    if ! grep -qE "^##[[:space:]]+\[?[vV]?${clean_re}(\]|([[:space:]]|$))" "$ROOT_DIR/CHANGELOG.md"; then
      echo "ERROR: CHANGELOG.md 缺少版本段 '## ${clean}'（release.yml 将无法精确提取发布说明）" >&2
      return 1
    fi
    echo "  CHANGELOG.md 已匹配版本段: ${clean}"
  fi
}

check_android() {
  local strict="${1:-1}"
  step "android: Kotlin / Java 编译检查"
  [ -f "$ROOT_DIR/android/settings.gradle" ] || { skip "未找到 android/settings.gradle"; return 0; }
  local cmd="" c gradle_home="${GRADLE_USER_HOME:-$HOME/.gradle}"
  if [ -x "$ROOT_DIR/android/gradlew" ]; then
    cmd="./gradlew"
  else
    for c in "${GRADLE_BIN:-}" "$(command -v gradle 2>/dev/null || true)" \
      $(ls -1d "$gradle_home"/wrapper/dists/gradle-9.*/*/gradle-9.*/bin/gradle 2>/dev/null | sort -Vr || true); do
      [ -n "$c" ] && [ -x "$c" ] || continue
      if "$c" --version 2>/dev/null | sed -n 's/^Gradle \([0-9]*\)\..*/\1/p' | head -n 1 | grep -qx 9; then
        cmd="$c"; break
      fi
    done
  fi
  if [ -z "$cmd" ]; then
    [ "$strict" = "1" ] && { echo "ERROR: 未找到 Gradle 9.x 或 android/gradlew" >&2; return 1; }
    skip "本机未安装 Gradle 9.x"; return 0
  fi
  local jdk=""
  for c in "${JAVA_HOME:-}" \
    "$HOME/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "$HOME/Library/Java/JavaVirtualMachines"/*/Contents/Home \
    "/Library/Java/JavaVirtualMachines"/*/Contents/Home; do
    [ -n "$c" ] && [ -x "$c/bin/java" ] && "$c/bin/java" -version 2>&1 | head -n 1 | grep -qE '"(1\.)?(1[7-9]|[2-9][0-9])(\.|")' && { jdk="$c"; break; }
  done
  if [ -z "$jdk" ] && ! (java -version 2>&1 | head -n 1 | grep -qE '"(1\.)?(1[7-9]|[2-9][0-9])(\.|")'); then
    [ "$strict" = "1" ] && { echo "ERROR: 未找到 JDK 17+" >&2; return 1; }
    skip "本机未安装 JDK 17+"; return 0
  fi
  (cd "$ROOT_DIR/android" && { [ -z "$jdk" ] || export JAVA_HOME="$jdk"; } && "$cmd" :app-player:compileReleaseKotlin :app-daemon:compileReleaseJavaWithJavac)
}

check_apple() {
  local strict="${1:-1}"
  step "apple: macOS Swift 6 + l10n + 签名编译校验"
  if [ "$(uname -s)" != "Darwin" ] || ! xcrun --find swiftc >/dev/null 2>&1; then
    [ "$strict" = "1" ] && { echo "ERROR: 需要 macOS 且安装 Xcode / Command Line Tools (swiftc)" >&2; return 1; }
    skip "非 macOS 或未找到 swiftc"; return 0
  fi
  DIST_DIR="$TMP_DIR/dist" bash "$ROOT_DIR/apple/build.sh" macos
}

check_linux() {
  local strict="${1:-1}"
  step "linux: GTK4 / Vala 编译检查"
  if [ "$(uname -s)" != "Linux" ] || ! command -v meson >/dev/null 2>&1 || ! command -v valac >/dev/null 2>&1; then
    [ "$strict" = "1" ] && { echo "ERROR: 需要 Linux 且安装 meson / valac / GTK4 开发依赖" >&2; return 1; }
    skip "非 Linux 或缺少 meson/valac"; return 0
  fi
  DIST_DIR="$TMP_DIR/dist" bash "$ROOT_DIR/linux/build.sh" deb
}

check_windows() {
  local strict="${1:-1}"
  step "windows: Win32 / Direct2D 编译检查"
  local ok=0
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) command -v g++ >/dev/null 2>&1 && ok=1 ;;
    *) command -v x86_64-w64-mingw32-g++ >/dev/null 2>&1 && command -v cmake >/dev/null 2>&1 && ok=1 ;;
  esac
  if [ "$ok" -eq 0 ]; then
    [ "$strict" = "1" ] && { echo "ERROR: 缺少 MinGW/llvm-mingw (x86_64-w64-mingw32-g++) 或 cmake" >&2; return 1; }
    skip "本机未安装 Windows MinGW 交叉编译工具链"; return 0
  fi
  DIST_DIR="$TMP_DIR/dist" WIN_BUILD_DIR="$TMP_DIR/win-build" bash "$ROOT_DIR/windows/build.sh" amd64
}

for t in "${TARGETS[@]}"; do
  case "$t" in
    all)
      check_server
      check_hygiene
      check_commits "$COMMITS_BASE"
      check_android 0
      check_apple 0
      check_linux 0
      check_windows 0
      ;;
    server) check_server ;;
    hygiene) check_hygiene ;;
    commits) check_commits "$COMMITS_BASE" ;;
    release) check_release "$RELEASE_TAG" ;;
    android) check_android 1 ;;
    apple) check_apple 1 ;;
    linux) check_linux 1 ;;
    windows) check_windows 1 ;;
    *) echo "ERROR: 未知检查目标: $t" >&2; exit 2 ;;
  esac
done

printf '\n=== VERIFY PASS (%s) ===\n' "${TARGETS[*]}"
