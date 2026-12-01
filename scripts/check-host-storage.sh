#!/usr/bin/env bash
# check-host-storage.sh —— M3.0.8 T2（G2）：宿主底盘检查（单点真源，宿主执行）
#
# 背景（G2）：2026-12-01 环境重启后 dockerd 未加载 daemon.json，data-root 落回 9.8G
# 的 /var/lib/docker 小分区，up.sh 只报 dnsmasq/caddy 失败，看不出根因。selfcheck 21 项
# 里也没有宿主 Docker Root Dir / 磁盘水位 / Tailscale 的任何检查。本脚本补齐"底盘必检"。
#
# 三条断言（任一失败 → status=FAIL，退出码非 0）：
#   A. docker info --format '{{.DockerRootDir}}' == EXPECT_DOCKER_ROOT（默认 /ags/workbuddy-data/docker-main）。
#      落回 /var/lib/docker（小分区）→ 明确指引：按 docs/records/执行日志/2026-12-01.md 哨兵路径重启 dockerd。
#   B. data-root 所在分区剩余空间 ≥ MIN_FREE_PCT%（默认 10），用 df -P 解析。
#   C. tailscaled 进程在跑 + tailscale status 本机节点非 offline + Funnel 三端口(443/8443/10000)本地回源可达。
#
# Jenkins controller/agent 容器无 docker/tailscale CLI 与 docker.sock，故本脚本在宿主执行，
# 结果写共享报告卷 .internal/.host_storage.signal，由 Job verify-host-storage 只读消费。
# 反证：EXPECT_DOCKER_ROOT=/var/lib/docker → A 断言 FAIL 并输出指引；
#       DF_MOCK='<df -P 单行>' 或 MIN_FREE_PCT=99 → B 断言 FAIL。
#
# 用法:
#   bash scripts/check-host-storage.sh                 # 执行检查 + 写信号（信号路径由 lib 解析）
#   bash scripts/check-host-storage.sh <signal_path>    # 自定义信号路径（测试）
# 环境变量：
#   EXPECT_DOCKER_ROOT  期望的 data-root（默认 /ags/workbuddy-data/docker-main）
#   MIN_FREE_PCT        最低空闲百分比（默认 10）
#   DF_MOCK             模拟 df -P 输出的一行（反证 B 用，格式同 df -P）
#   CHECK_NO_SIGNAL=1   只跑断言不写信号（up.sh 前置用，stdout 仍打印）
#   SELFCHECK_REPORTS_HOST  报告卷宿主路径（缺省由 lib 解析）
#   SELFCHECK_RUN_ID    本轮运行标识（可选，写进信号供身份校验）
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$REPO"

EXPECT_ROOT="${EXPECT_DOCKER_ROOT:-/ags/workbuddy-data/docker-main}"
MIN_FREE="${MIN_FREE_PCT:-10}"
DF_MOCK="${DF_MOCK:-}"
NO_SIGNAL="${CHECK_NO_SIGNAL:-0}"

rc=0
detail=()

fail() { echo "✗ $*"; detail+=("$1"); rc=1; }
pass() { echo "✓ $*"; }

# ---- 断言 A：Docker Root Dir ----
actual_root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo unknown)"
echo "[host-storage] docker root dir: $actual_root (expect=$EXPECT_ROOT)"
if [ "$actual_root" != "$EXPECT_ROOT" ]; then
  if [ "$actual_root" = "/var/lib/docker" ]; then
    fail "A: data-root 落回 /var/lib/docker（小分区）。按 docs/records/执行日志/2026-12-01.md 哨兵路径重启 dockerd：rm /var/run/cloudstudio/dockerd/.dockerd → supervisord 自动拉起并加载 daemon.json"
  else
    # 反证场景（EXPECT_DOCKER_ROOT=/var/lib/docker）也给出同一指引文案，便于审计。
    if [ "$EXPECT_ROOT" = "/var/lib/docker" ]; then
      fail "A: 期望值被改为 /var/lib/docker（小分区）。真实 root=$actual_root；若实际落回小分区，按 docs/records/执行日志/2026-12-01.md 哨兵路径重启 dockerd"
    else
      fail "A: docker root dir=$actual_root != expect=$EXPECT_ROOT"
    fi
  fi
else
  pass "A: docker root dir 正确"
fi

# ---- 断言 B：分区剩余空间 ----
if [ -n "$DF_MOCK" ]; then
  dline="$DF_MOCK"
  echo "[host-storage] df（MOCK）: $dline"
else
  dline="$(df -P "$actual_root" 2>/dev/null | tail -1)"
  echo "[host-storage] df: $dline"
fi
# df -P 单行：Filesystem 1024-blocks Used Available Capacity Mounted-on
# Capacity 形如 42%；取第 5 字段的百分数，空闲 = 100 - used_pct。
cap="$(printf '%s\n' "$dline" | awk '{print $5}' | tr -d '%')"
if [ -z "$cap" ] || ! printf '%s' "$cap" | grep -qE '^[0-9]+$'; then
  fail "B: 无法解析 df 水位: $dline"
else
  free_pct=$(( 100 - cap ))
  echo "[host-storage] 空闲 ${free_pct}%（阈值 ≥${MIN_FREE}%）"
  if [ "$free_pct" -lt "$MIN_FREE" ]; then
    fail "B: 分区空闲 ${free_pct}% < ${MIN_FREE}%"
  else
    pass "B: 分区空闲 ${free_pct}%"
  fi
fi

# ---- 断言 C：tailscaled + 节点 online + Funnel 三端口回源 ----
tspids="$(pgrep -x tailscaled 2>/dev/null | tr '\n' ' ')"
if [ -z "$(printf '%s' "$tspids" | tr -d ' ')" ]; then
  fail "C: tailscaled 进程未运行"
else
  pass "C: tailscaled 进程在跑 (pid=$tspids)"
fi
tsline="$(tailscale status 2>/dev/null | grep 'orgflow-sandbox' | head -1)"
echo "[host-storage] tailscale: ${tsline:-（无输出）}"
if [ -z "$tsline" ]; then
  fail "C: tailscale status 无本机节点"
elif printf '%s' "$tsline" | grep -q 'offline'; then
  fail "C: Tailscale 节点 offline"
else
  pass "C: Tailscale 节点 online"
fi
# Funnel 三端口本地回源可达（经 router/Caddy 回环 + Host 头，与 verify-feature 同法）
DEFAULTS="$ROOT_DIR/config/defaults.env"
PH="$(sed -n 's/^PUBLIC_HOST=//p' "$DEFAULTS" 2>/dev/null | head -1)"; PH="${PH:-orgflow-sandbox.tail0b7621.ts.net}"
PP="$(sed -n 's/^PUBLIC_PORT=//p' "$DEFAULTS" 2>/dev/null | head -1)"; PP="${PP:-18081}"
CI="$(sed -n 's/^IP_CADDY=//p' "$DEFAULTS" 2>/dev/null | head -1)"; CI="${CI:-192.168.90.10}"
for port in 443 8443 10000; do
  case "$port" in
    10000) back="http://127.0.0.1:18086/" ;;
    *)     back="http://$CI:$PP/status" ;;
  esac
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 6 -H "Host: $PH" "$back" 2>/dev/null)"
  echo "[host-storage] Funnel :$port 回源 $back -> $code"
  if printf '%s' "$code" | grep -qE '^2[0-9][0-9]$|^3[0-9][0-9]$'; then
    pass "C: Funnel :$port 回源可达 ($code)"
  else
    fail "C: Funnel :$port 回源不可达 ($code, back=$back)"
  fi
done

# ---- 汇总 ----
if [ "$rc" -eq 0 ]; then
  echo "✓ 宿主底盘三项断言全过（data-root=$actual_root 空闲=${free_pct:-?}% tailscale=online funnel=OK）"
  STATUS=PASS
else
  echo "✗ 宿主底盘检查 FAIL（${#detail[@]} 项失败）"
  STATUS=FAIL
fi

# ---- 写信号（共享卷 .internal/，供 verify-host-storage Job 消费）----
if [ "$NO_SIGNAL" != "1" ]; then
  # shellcheck source=lib/reports-path.sh
  source "$REPO/scripts/lib/reports-path.sh"
  REPORTS_HOST="$(resolve_reports_host)" || exit 1
  SIGNAL="${1:-$REPORTS_HOST/.internal/.host_storage.signal}"
  mkdir -p "$(dirname "$SIGNAL")"
  RUN_ID="${SELFCHECK_RUN_ID:-$(date -u +%s)-$$}"
  TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  detail_flat="$(printf '%s;' "${detail[@]}" 2>/dev/null | tr '|' '/' | tr '\n' ' ')"
  printf 'sig=1|run_id=%s|ts=%s|status=%s|root=%s|free=%s|detail=%s\n' \
    "$RUN_ID" "$TS" "$STATUS" "$actual_root" "${free_pct:-unknown}" "${detail_flat:-ok}" > "$SIGNAL"
  echo "[host-storage] 信号 status=$STATUS → $SIGNAL"
fi

exit "$rc"
