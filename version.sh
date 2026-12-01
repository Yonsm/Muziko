#!/usr/bin/env bash
# 版本号单一来源（Git Tag）：显式传参 > HEAD 精确 Tag > 最近 Tag.<提交数> > 当天日期（YYYY.MM.DD）。
# --code 输出单调递增正整数构建号（a*10000000 + b*100000 + c*1000 + d；日期兜底 YYYYMMDD，最小 1）。
set -euo pipefail

mode="name"
[ "${1:-}" = "--code" ] && { mode="code"; shift; }

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
version="${1:-}"
m=(--match '[0-9]*' --match 'v[0-9]*' --match 'V[0-9]*')

if [ -z "${version}" ]; then
  if desc="$(git -C "${root}" describe --tags --long "${m[@]}" 2>/dev/null)"; then
    d="${desc%-g*}"; c="${d##*-}"; t="${d%-*}"
    version="${t}$([ "${c}" -gt 0 ] && printf '.%s' "${c}")"
  elif t="$(git -C "${root}" tag -l '[0-9]*' 'v[0-9]*' 'V[0-9]*' --sort=-v:refname 2>/dev/null | head -n1)" && [ -n "${t}" ]; then
    c="$(git -C "${root}" rev-list --count "${t}..HEAD" 2>/dev/null || echo 0)"
    version="${t}$([ "${c}" -gt 0 ] && printf '.%s' "${c}")"
  fi
fi
version="${version:-$(date +%Y.%m.%d)}"

[[ "${version}" =~ ^[vV]?[0-9][0-9A-Za-z.+~-]*$ ]] || { echo "版本号无效: ${version}" >&2; exit 1; }

if [ "${mode}" = "code" ]; then
  IFS=. read -r a b c d _ <<< "${version%%[-+~]*}"
  a=$((10#0${a//[^0-9]/})); b=$((10#0${b//[^0-9]/})); c=$((10#0${c//[^0-9]/})); d=$((10#0${d//[^0-9]/}))
  if (( a >= 2000 && d == 0 )); then
    n=$(( a * 10000 + b * 100 + c ))
  else
    (( b > 99 )) && b=99; (( c > 99 )) && c=99; (( d > 999 )) && d=999
    n=$(( a * 10000000 + b * 100000 + c * 1000 + d ))
  fi
  printf '%d\n' $(( n > 0 ? n : 1 ))
  exit 0
fi

printf '%s\n' "${version}"
