#!/usr/bin/env bash
# coverage-signal.sh —— M3.0.6 T2（E2）：覆盖矩阵信号采集（宿主侧，供 selfcheck 报告消费）
#
# 报告口径 21 项不含 feat-review-flow（评审流）与 verify-restore-drill（演练）。
# 本脚本在触发 selfcheck 前由 jenkins-trigger.sh 调用，采集这两项的"最近一次结果/时间"
# 写入共享报告卷信号文件 /reports/selfcheck/.coverage.signal（JSON）。controller 侧的
# selfcheck.Jenkinsfile 读它渲染报告顶部"覆盖矩阵"，并明确"总判 PASS 仅代表 21 项"。
#
# 取不到（Jenkins API 不可达 / drill.result 缺失）时写 unknown，信息项不判红。
# 用法: bash scripts/coverage-signal.sh [信号文件路径]
# 环境变量：JENKINS_URL / JENKINS_USER / JENKINS_PASS（取评审流）、DRILL_RESULT（默认 /data/drill/drill.result）、
#   SELFCHECK_REPORTS_HOST（宿主侧报告卷真实路径，默认 /ags/workbuddy-data/docker-main/volumes/orgflow-minimal_selfcheck_reports/_data）。
# 信号为纯文本单行 review_flow|restore_drill（controller 无 jq/python3，直接 cat+split 消费）。
set -uo pipefail
REPORTS_HOST="${SELFCHECK_REPORTS_HOST:-/ags/workbuddy-data/docker-main/volumes/orgflow-minimal_selfcheck_reports/_data}"
SIGNAL="${1:-$REPORTS_HOST/.coverage.signal}"
mkdir -p "$(dirname "$SIGNAL")"
JURL="${JENKINS_URL:-http://127.0.0.1:18081/jenkins}"; JURL="${JURL%/}"
U="${JENKINS_USER:-jenkins-ci}"; P="${JENKINS_PASS:-}"
DRILL_RESULT="${DRILL_RESULT:-/data/drill/drill.result}"

# --- 评审流最近一次：Jenkins API lastBuild[number,result,timestamp] ---
review="unknown"
if [ -n "$P" ]; then
  rb="$(curl -sgS --noproxy '*' -u "$U:$P" "$JURL/job/verify-gerrit-review-flow/api/json?tree=lastBuild[number,result,timestamp]" --max-time 10 2>/dev/null \
       | python3 -c '
import sys,json,datetime
try:
    d=json.load(sys.stdin); b=d.get("lastBuild") or {}
    n=b.get("number"); r=b.get("result"); t=b.get("timestamp")
    if n and r and t:
        ts=datetime.datetime.utcfromtimestamp(t/1000).strftime("%Y-%m-%dT%H:%M:%SZ")
        print("SUCCESS" if r=="SUCCESS" else r, "#%s@%s"%(n,ts))
    else:
        print("unknown")
except Exception:
    print("unknown")
' 2>/dev/null)"
  [ -n "$rb" ] && review="$rb"
fi
echo "[coverage] 评审流最近一次: $review"

# --- 演练最近一次：drill.result 的 result/finished_at/mode ---
drill="unknown"
if [ -f "$DRILL_RESULT" ]; then
  db="$(python3 -c '
import json,sys
try:
    d=json.load(open(sys.argv[1]))
    print("%s (%s, mode=%s)"%(d.get("result","unknown"), d.get("finished_at","unknown"), d.get("mode","unknown")))
except Exception:
    print("unknown")
' "$DRILL_RESULT" 2>/dev/null)"
  [ -n "$db" ] && drill="$db"
fi
echo "[coverage] 演练最近一次: $drill"

# 摘要内的 '|' 替换为 '/'，避免破坏管道分隔
review="$(printf '%s' "$review" | tr '|' '/')"
drill="$(printf '%s' "$drill" | tr '|' '/')"
printf '%s|%s\n' "$review" "$drill" > "$SIGNAL"
