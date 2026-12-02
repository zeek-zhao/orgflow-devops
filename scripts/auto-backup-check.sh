#!/usr/bin/env bash
# auto-backup-check.sh —— M3.0.6 T1 / M3.0.9 T5（H5）：备份状态信号（宿主侧，只读）
#
# M3.0.9 T5 判据改造："多久没备份"→"这次起来验过没有"。
#   备份补跑的唯一入口是 up.sh（full 启动前无条件补跑 backup-run.sh 并写 .startup-anchor），
#   本脚本不再按 20h 年龄补跑（删判据），只读 status.json 的 finished_at/verify.ok 写信号，
#   供 selfcheck 报告顶部写事实陈述 "backup: <finished_at>（verify ok，本次启动后已验）"。
#   只读、单次、不注册 cron/守护/定时调度。
#
# 信号（单行 key=value|...，兼容 m3.0.7 身份/时效校验）：
#   sig=1|run_id=<id>|ts=<UTC ISO>|status=<OK|FAIL>|finished_at=<ISO>|verify=<ok|fail>|detail=<...>
#   status=OK：status.json verify.ok=true 且 exit_code=0（本次启动后已验）；
#   status=FAIL：verify.ok!=true / exit_code!=0 / status.json 缺失 → selfcheck 拉红。
#   不再有 SKIP(age=Xh)、不再补跑。
#
# 手动入口（保留）：bash scripts/auto-backup-check.sh --run  # 显式补跑一次 backup-run.sh 后再读状态。
#
# 用法: bash scripts/auto-backup-check.sh [信号文件路径] [--run]
# 环境变量：BACKUP_ROOT（默认 /data/backups）、AUTO_BACKUP=false（pre-hook 显式关闭）、
#   SELFCHECK_REPORTS_HOST / SELFCHECK_RUN_ID 同宿主信号惯例。
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/reports-path.sh
source "$REPO/scripts/lib/reports-path.sh"
REPORTS_HOST="$(resolve_reports_host)" || exit 1
SIGNAL="${1:-$REPORTS_HOST/.internal/.auto_backup.signal}"
BACKUP_ROOT="${BACKUP_ROOT:-/data/backups}"
mkdir -p "$(dirname "$SIGNAL")"

RUN_ID="${SELFCHECK_RUN_ID:-$(date -u +%s)-$$}"
TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

write_signal() {
  # $1=status(OK/FAIL) $2=finished_at $3=verify(ok/fail) $4=detail；detail 内不得含 '|'
  local status="$1" fin="$2" verify="$3" detail="$4"
  detail="$(printf '%s' "$detail" | tr '|' '/')"
  printf 'sig=1|run_id=%s|ts=%s|status=%s|finished_at=%s|verify=%s|detail=%s\n' \
    "$RUN_ID" "$TS" "$status" "$fin" "$verify" "$detail" > "$SIGNAL"
}

# 手动入口：--run 显式补跑一次（生产 pre-hook 不传，补跑唯一入口仍是 up.sh）
for a in "$@"; do [ "$a" = "--run" ] && { bash "$REPO/scripts/backup-run.sh" "$BACKUP_ROOT"; break; }; done

STATUS="$BACKUP_ROOT/status.json"
read_state() {
  python3 - "$STATUS" <<'PY'
import json,sys
try:
    d=json.load(open(sys.argv[1],encoding='utf-8'))
    fin=d.get('finished_at','unknown')
    vok=d.get('verify',{}).get('ok') is True
    ec=d.get('exit_code')
    ok = vok and ec==0
    print(('OK' if ok else 'FAIL')+'\t'+fin+'\t'+('ok' if ok else 'fail'))
except Exception:
    print('FAIL\tunknown\tfail')
PY
}

state="$(read_state)"
st="$(printf '%s' "$state" | cut -f1)"
fin="$(printf '%s' "$state" | cut -f2)"
verify="$(printf '%s' "$state" | cut -f3)"
echo "[auto-backup] status=$st finished_at=$fin verify=$verify run_id=$RUN_ID ts=$TS（m3.0.9 T5：只读状态，不判年龄/不补跑）"
if [ "$st" = "OK" ]; then
  write_signal "OK" "$fin" "$verify" "本次启动后已验（verify ok）"
else
  echo "✗ [auto-backup] status.json verify.ok!=true 或缺失（完整性维度判红，m3.0.9 T5）" >&2
  write_signal "FAIL" "$fin" "$verify" "status.json verify.ok!=true/exit_code!=0 或缺失"
fi
# 钩子自身恒 exit 0：备份失败由信号 FAIL 拉红报告总判，不中断自检触发。
exit 0
