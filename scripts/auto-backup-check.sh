#!/usr/bin/env bash
# auto-backup-check.sh —— M3.0.6 T1（E1）：自检触发前的备份新鲜度补跑（宿主侧，非定时器）
#
# 背景（E1）：备份原本只有 up.sh 启动补跑 + 手动 make backup 两条路。服务连续运行 >26h
#   就没有任何新备份，verify-backup 必红。本脚本提供第三条"每次自检顺手补一次"的路，
#   由 jenkins-trigger.sh 在触发 selfcheck 前于**宿主**调用（Jenkins 容器内无 docker，
#   无法自己跑 backup-run.sh），单次执行、跑完即退，不注册 cron/守护/自动调度。
#
# 判定：读 <root>/latest 指向目录名里的 UTC 时间戳算年龄（小时）：
#   - <=20h 且目录存在：跳过，结果 SKIP(age=Xh)；
#   - >20h 或缺失：前台执行一次 scripts/backup-run.sh（单次，非定时）；
#     rc=0 → OK(age=Xh)；rc!=0 → FAIL(rc=N)（backup-run.sh 已把失败态写进 status.json）。
# 结果以 JSON 写入信号文件 <signal>（默认 /reports/selfcheck/.auto_backup.signal），
#   供 selfcheck.Jenkinsfile 在报告里新增 backup_auto 字段并把 FAIL 拉红总判。
#
# 用法: bash scripts/auto-backup-check.sh [信号文件路径]
# 环境变量：BACKUP_ROOT（默认 /data/backups）、AUTO_BACKUP=false（显式关闭，钩子侧也应判断）、
#   SELFCHECK_REPORTS_HOST（宿主侧报告卷真实路径，默认 /ags/workbuddy-data/docker-main/volumes/orgflow-minimal_selfcheck_reports/_data）、
#   BACKUP_FAKE_NOW（仅测试注入"当前时间"，用于造 27h 旧 latest）、
#   BACKUP_TAR_ALWAYS_FAIL=1（仅反证：让 backup-run.sh 失败）。
# 信号为纯文本单行 status|age_h|rc|detail（controller 无 jq/python3，直接 cat+split 消费）。
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPORTS_HOST="${SELFCHECK_REPORTS_HOST:-/ags/workbuddy-data/docker-main/volumes/orgflow-minimal_selfcheck_reports/_data}"
SIGNAL="${1:-$REPORTS_HOST/.auto_backup.signal}"
BACKUP_ROOT="${BACKUP_ROOT:-/data/backups}"
THRESHOLD_H="${AUTO_BACKUP_AGE_H:-20}"
mkdir -p "$(dirname "$SIGNAL")"

write_signal() {
  # $1=status(SKIP/OK/FAIL) $2=age_h $3=rc $4=detail；detail 内不得含 '|'
  local status="$1" age="$2" rc="$3" detail="$4"
  detail="$(printf '%s' "$detail" | tr '|' '/')"
  printf '%s|%s|%s|%s\n' "$status" "$age" "$rc" "$detail" > "$SIGNAL"
}

now_epoch() {
  if [ -n "${BACKUP_FAKE_NOW:-}" ]; then
    date -d "$BACKUP_FAKE_NOW" +%s 2>/dev/null || date -u +%s
  else
    date -u +%s
  fi
}

latest="$(cat "$BACKUP_ROOT/latest" 2>/dev/null || true)"
age_h=999999
if [ -n "$latest" ] && [ -d "$latest" ]; then
  bname="$(basename "$latest")"
  bepoch="$(date -u -d "${bname:0:4}-${bname:4:2}-${bname:6:2} ${bname:9:2}:${bname:11:2}:${bname:13:2} UTC" +%s 2>/dev/null || echo 0)"
  if [ "$bepoch" -gt 0 ]; then
    age_h=$(( ($(now_epoch) - bepoch) / 3600 ))
    [ "$age_h" -lt 0 ] && age_h=0
  fi
fi

echo "[auto-backup] latest=${latest:-无} age=${age_h}h 阈值=${THRESHOLD_H}h"
if [ -n "$latest" ] && [ -d "$latest" ] && [ "$age_h" -le "$THRESHOLD_H" ]; then
  echo "[auto-backup] SKIP(age=${age_h}h ≤${THRESHOLD_H}h)"
  write_signal "SKIP" "$age_h" 0 "age=${age_h}h <= ${THRESHOLD_H}h"
  exit 0
fi

echo "[auto-backup] 触发前台补跑 backup-run.sh（单次，非定时器）"
bash "$REPO/scripts/backup-run.sh" "$BACKUP_ROOT"
brc=$?
if [ "$brc" -eq 0 ]; then
  echo "[auto-backup] OK：补跑成功（rc=0）"
  write_signal "OK" "$age_h" 0 "backup-run.sh 补跑完成"
else
  echo "✗ [auto-backup] FAIL：补跑失败 rc=$brc（状态已由 backup-run.sh 写失败态，自检将红）" >&2
  write_signal "FAIL" "$age_h" "$brc" "backup-run.sh rc=$brc"
fi
# 钩子自身恒 exit 0：备份失败不中断自检，由信号 FAIL 拉红报告总判。
exit 0
