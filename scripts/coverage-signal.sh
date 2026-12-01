#!/usr/bin/env bash
# coverage-signal.sh —— M3.0.6 T2（E2）：覆盖矩阵信号采集（宿主侧，供 selfcheck 报告消费）
#
# 报告口径 21 项不含 feat-review-flow（评审流）与 verify-restore-drill（演练）。
# 本脚本在触发 selfcheck 前由 jenkins-trigger.sh 调用，采集这两项的"最近一次结果/时间"
# 写入共享报告卷信号文件，controller 侧 selfcheck.Jenkinsfile 读它渲染"覆盖矩阵"。
#
# M3.0.7 三项加固：
#   T1（F1）：信号带身份与时效——sig=1|run_id=<id>|ts=<ISO>|collected_at=<ISO>|review=..|drill=..
#             ts 为信号生成时刻（selfcheck 校验与构建开始相差≤15min，否则 STALE）；
#             run_id 与 jenkins-trigger 传入的 SELFCHECK_RUN_ID 一致（UI 直触发时参数缺失只校验 ts）。
#   T2（F2）：信号落到报告卷非公开子目录 .internal/（Caddy 对 /reports/*/.* 返回 404）。
#   T3（F3）：报告卷宿主路径统一由 scripts/lib/reports-path.sh 解析，不再硬编码。
#   T4（F4）：collected_at 为覆盖数据的最近采集时刻（评审流/演练结果时间较早者），
#             selfcheck 报告据此在覆盖矩阵行显示采集时间，>24h 标"陈旧"（信息项，不判红）。
#   m3.0.8 T4（G4）：信号增加 review_ts/drill_ts，报告按行渲染各自采集时间，不再共用 collected_at。
#
# 取不到（Jenkins API 不可达 / drill.result 缺失）时写 unknown，信息项不判红。
# 用法: bash scripts/coverage-signal.sh [信号文件路径]
# 环境变量：JENKINS_URL / JENKINS_USER / JENKINS_PASS（取评审流）、DRILL_RESULT（默认 /data/drill/drill.result）、
#   SELFCHECK_REPORTS_HOST（缺省由 docker volume inspect 解析）、SELFCHECK_RUN_ID（本轮运行标识）。
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/reports-path.sh
source "$REPO/scripts/lib/reports-path.sh"
REPORTS_HOST="$(resolve_reports_host)" || exit 1
SIGNAL="${1:-$REPORTS_HOST/.internal/.coverage.signal}"
mkdir -p "$(dirname "$SIGNAL")"
JURL="${JENKINS_URL:-http://127.0.0.1:18081/jenkins}"; JURL="${JURL%/}"
U="${JENKINS_USER:-jenkins-ci}"; P="${JENKINS_PASS:-}"
DRILL_RESULT="${DRILL_RESULT:-/data/drill/drill.result}"
RUN_ID="${SELFCHECK_RUN_ID:-$(date -u +%s)-$$}"
TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

# --- 评审流最近一次：Jenkins API lastBuild[number,result,timestamp] ---
# 输出 "摘要<TAB>结果时间ISO"；取不到时间则第二段空。
review="unknown"; review_ts=""
if [ -n "$P" ]; then
  rb="$(curl -sgS --noproxy '*' -u "$U:$P" "$JURL/job/verify-gerrit-review-flow/api/json?tree=lastBuild[number,result,timestamp]" --max-time 10 2>/dev/null \
       | python3 -c '
import sys,json,datetime
try:
    d=json.load(sys.stdin); b=d.get("lastBuild") or {}
    n=b.get("number"); r=b.get("result"); t=b.get("timestamp")
    if n and r and t:
        ts=datetime.datetime.utcfromtimestamp(t/1000).strftime("%Y-%m-%dT%H:%M:%SZ")
        print(("SUCCESS" if r=="SUCCESS" else r)+" #%s@%s"%(n,ts)+"\t"+ts)
    else:
        print("unknown\t")
except Exception:
    print("unknown\t")
' 2>/dev/null)"
  if [ -n "$rb" ]; then
    review="$(printf '%s' "$rb" | cut -f1)"
    review_ts="$(printf '%s' "$rb" | cut -f2)"
  fi
fi
[ -n "$review" ] || review="unknown"
echo "[coverage] 评审流最近一次: $review (ts=$review_ts)"

# --- 演练最近一次：drill.result 的 result/finished_at/mode ---
# 输出 "摘要<TAB>finished_at"；取不到时间则第二段空。
drill="unknown"; drill_ts=""
if [ -f "$DRILL_RESULT" ]; then
  db="$(python3 -c '
import json,sys
try:
    d=json.load(open(sys.argv[1]))
    fin=d.get("finished_at","unknown")
    print("%s (%s, mode=%s)"%(d.get("result","unknown"), fin, d.get("mode","unknown"))+"\t"+(fin if fin!="unknown" else ""))
except Exception:
    print("unknown\t")
' "$DRILL_RESULT" 2>/dev/null)"
  if [ -n "$db" ]; then
    drill="$(printf '%s' "$db" | cut -f1)"
    drill_ts="$(printf '%s' "$db" | cut -f2)"
  fi
fi
[ -n "$drill" ] || drill="unknown"
echo "[coverage] 演练最近一次: $drill (ts=$drill_ts)"

# --- collected_at（T4）：评审流/演练结果时间中较早者，代表覆盖数据最久未更新的时刻 ---
# 两者都取不到时用信号生成时刻 TS（此时不标陈旧）。
collected_at="$TS"
if [ -n "$review_ts" ] && [ -n "$drill_ts" ]; then
  # ISO8601 Z 串可按字典序比较（同格式 UTC）
  if [[ "$review_ts" < "$drill_ts" ]]; then collected_at="$review_ts"; else collected_at="$drill_ts"; fi
elif [ -n "$review_ts" ]; then
  collected_at="$review_ts"
elif [ -n "$drill_ts" ]; then
  collected_at="$drill_ts"
fi

# 摘要内的 '|' 替换为 '/'，避免破坏管道分隔
review="$(printf '%s' "$review" | tr '|' '/')"
drill="$(printf '%s' "$drill" | tr '|' '/')"
printf 'sig=1|run_id=%s|ts=%s|collected_at=%s|review_ts=%s|drill_ts=%s|review=%s|drill=%s\n' \
  "$RUN_ID" "$TS" "$collected_at" "${review_ts:-unknown}" "${drill_ts:-unknown}" "$review" "$drill" > "$SIGNAL"
echo "[coverage] 信号 run_id=$RUN_ID ts=$TS collected_at=$collected_at review_ts=$review_ts drill_ts=$drill_ts → $SIGNAL"
