#!/usr/bin/env bash
# sample-302.sh —— M3.0.6 T4（E5）：302 自跳窗口排查采样（诊断辅助，非定时器/守护）
#
# 对三条 Funnel 入口每 2s 采样一次，记录 HTTP 码与 Location，重点检测
# "302 且 Location 与请求 URL 相同"（浏览器重定向循环）的异常。
# 用法: [DURATION_SEC=1800] [INTERVAL_SEC=2] bash scripts/sample-302.sh <logfile>
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
LOG="${1:-/tmp/sample302.log}"
DURATION="${DURATION_SEC:-1800}"
INTERVAL="${INTERVAL_SEC:-2}"
# 域名从配置真源读取（不写死网关域名）
BASE="$(grep -E '^PUBLIC_HOST=' config/defaults.env 2>/dev/null | head -1 | cut -d= -f2-)"
[ -n "$BASE" ] || { echo "✗ 无法从 config/defaults.env 读 PUBLIC_HOST" >&2; exit 2; }
URLS=(
  "https://$BASE/"
  "https://$BASE:8443/jenkins/login"
  "https://$BASE:10000/v2/"
)
: > "$LOG"
echo "start=$(date -u +%FT%TZ) duration=${DURATION}s interval=${INTERVAL}s" >> "$LOG"
end=$(( $(date +%s) + DURATION ))
total=0; ok=0; bad302=0; err=0
while [ "$(date +%s)" -lt "$end" ]; do
  ts="$(date -u +%FT%TZ)"
  for url in "${URLS[@]}"; do
    # -w code|redirect_url；不跟随跳转
    line="$(curl -s -o /dev/null -w '%{http_code}|%{redirect_url}' --max-time 10 "$url" 2>/dev/null)"
    code="${line%%|*}"; loc="${line#*|}"
    total=$((total+1))
    if [ "$code" = "302" ] && [ "$loc" = "$url" ]; then
      bad302=$((bad302+1))
      echo "$ts SELF302 $url -> 302 Location=$loc" >> "$LOG"
    elif [ "$code" = 200 ] || [ "$code" = 301 ] || [ "$code" = 401 ] || [ "$code" = 403 ] || [ "$code" = 404 ] || [ "$code" = 308 ]; then
      ok=$((ok+1))
    else
      err=$((err+1))
      echo "$ts ERR $url -> $code loc=$loc" >> "$LOG"
    fi
  done
  sleep "$INTERVAL"
done
echo "end=$(date -u +%FT%TZ)" >> "$LOG"
echo "SUMMARY total=$total ok=$ok self302=$bad302 other_err=$err" >> "$LOG"
echo "SUMMARY total=$total ok=$ok self302=$bad302 other_err=$err"
