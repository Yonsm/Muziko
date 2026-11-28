#!/usr/bin/env bash
# 版本号单一来源（Git Tag）：显式传参优先，否则原样取最新 Git Tag，无 Tag 兜底当前日期（YYYY.MM.DD）。
# 加 --code 输出正整数构建号（major*10000 + minor*100 + patch，最小 1）。
set -euo pipefail

mode="name"
if [ "${1:-}" = "--code" ]; then
  mode="code"
  shift
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
version="${1:-}"

if [ -z "${version}" ]; then
  tag="$(git -C "${root}" describe --tags --abbrev=0 --match '[0-9]*' --match 'v[0-9]*' --match 'V[0-9]*' 2>/dev/null || true)"
  if [ -z "${tag}" ]; then
    tag="$(git -C "${root}" tag -l '[0-9]*' 'v[0-9]*' 'V[0-9]*' --sort=-v:refname 2>/dev/null | head -n1 || true)"
  fi
  version="${tag}"
fi
version="${version:-$(date +%Y.%m.%d)}"

# 限制为合法版本字符，防止注入引号或路径。
if [[ ! "${version}" =~ ^[vV]?[0-9][0-9A-Za-z.+~-]*$ ]]; then
  echo "版本号无效: ${version}" >&2
  exit 1
fi

if [ "${mode}" = "code" ]; then
  IFS=. read -r _a _b _c <<< "${version%%[-+~]*}"
  _n=$(( 10#0${_a//[^0-9]/}*10000 + 10#0${_b//[^0-9]/}*100 + 10#0${_c//[^0-9]/} ))
  printf '%d\n' $(( _n > 0 ? _n : 1 ))
  exit 0
fi

printf '%s\n' "${version}"
