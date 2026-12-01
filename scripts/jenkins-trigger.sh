#!/usr/bin/env bash
# jenkins-trigger.sh —— 触发单个 Job 并等待结果、打印 console（m2.5.3 验收辅助）
# 用法：JENKINS_PASS=... bash scripts/jenkins-trigger.sh <job> [paramsQuery] [timeoutMin]
#   timeoutMin：等待结果的上限（分钟，默认 6）；m3.0.5 T4 由 verify-all.sh 按 checks.tsv 传入。
#   超时以 exit 5 + "result: TIMEOUT" 结束，调用方据此判 FAIL(timeout)，不写 UNKNOWN。
set -uo pipefail
JURL="${JENKINS_URL:-http://127.0.0.1:18081/jenkins}"; JURL="${JURL%/}"
U="${JENKINS_USER:-jenkins-ci}"; P="${JENKINS_PASS:-}"
JOB="${1:-}"; QUERY="${2:-}"; TIMEOUT_MIN="${3:-${TIMEOUT_MIN:-6}}"
# 等待上限换算为轮询次数（每次 sleep 3s）。校验为正整数，非法则回落默认 6。
case "$TIMEOUT_MIN" in ''|*[!0-9]*) TIMEOUT_MIN=6;; esac
[ "$TIMEOUT_MIN" -gt 0 ] 2>/dev/null || TIMEOUT_MIN=6
WAIT_N=$(( TIMEOUT_MIN * 60 / 3 ))
[[ -n "$JOB" && -n "$P" ]] || { echo "usage: jenkins-trigger.sh <job> [paramsQuery] (需 JENKINS_PASS)" >&2; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# M3.0.7 T1（F1）：生成并 export 本轮 run_id，供两个 pre-hook 共享写进信号。
# 格式 <epoch>-<pid>；selfcheck.Jenkinsfile 比对信号 run_id 与本次构建参数，
# 不一致/ts 超 15min 即判 STALE（信号非本轮）。UI 直触发无 run_id 参数时只校验 ts。
# 允许调用方预置 SELFCHECK_RUN_ID（桩测/反证场景）。
export SELFCHECK_RUN_ID="${SELFCHECK_RUN_ID:-$(date -u +%s)-$$}"

# M3.0.6 T1（E1）：自检触发前的备份补跑钩子（宿主侧，非定时器）。
# Jenkins 容器内无 docker，backup-run.sh 只能在宿主跑；这里在触发 selfcheck 前调用
# auto-backup-check.sh 读 latest 年龄，>20h/缺失则前台补一次备份，结果写信号文件供
# selfcheck 报告消费。AUTO_BACKUP=false 可显式关闭（手动巡检/反证场景）。
if [ "$JOB" = "selfcheck" ] && [ "${AUTO_BACKUP:-true}" != "false" ]; then
  if [ -f "$SCRIPT_DIR/auto-backup-check.sh" ]; then
    echo "=== [pre-hook] 自检前备份新鲜度检查（非定时器，单次）==="
    bash "$SCRIPT_DIR/auto-backup-check.sh" || echo "⚠ [pre-hook] 备份钩子异常（不中断触发，报告将显示）"
  fi
fi

# M3.0.6 T2（E2）：覆盖矩阵信号（评审流/演练摘要）。宿主读 Jenkins API + drill.result，
# 写共享报告卷供 controller 侧 selfcheck 报告消费（controller 无 drill 挂载、无 API 凭据）。
if [ "$JOB" = "selfcheck" ] && [ -f "$SCRIPT_DIR/coverage-signal.sh" ]; then
  echo "=== [pre-hook] 采集覆盖矩阵信号（评审流/演练，不在 21 项内）==="
  bash "$SCRIPT_DIR/coverage-signal.sh" || echo "⚠ [pre-hook] 覆盖矩阵采集异常（报告将显示 unknown）"
fi
# M3.0.8 T2（G2）：宿主底盘信号（Docker Root Dir / 磁盘 / Tailscale）。宿主脚本在宿主执行
# （Jenkins 容器无 docker/tailscale CLI 与 docker.sock），写共享卷供 verify-host-storage Job 消费。
# selfcheck（含 guard-host-storage 行）与直接触发 verify-host-storage 时都刷新；HOST_STORAGE=false 可关。
if [ -f "$SCRIPT_DIR/check-host-storage.sh" ] \
   && { [ "$JOB" = "selfcheck" ] || [ "$JOB" = "verify-host-storage" ]; } \
   && [ "${HOST_STORAGE:-true}" != "false" ]; then
  echo "=== [pre-hook] 宿主底盘检查（Docker Root Dir / 磁盘 / Tailscale，非定时器）==="
  bash "$SCRIPT_DIR/check-host-storage.sh" || echo "⚠ [pre-hook] 宿主底盘检查 FAIL（verify-host-storage 将判红并给指引）"
fi

# M3.0.8 T3（G3）：同源可审计信号（本地 HEAD tree 与远端分支 tree 比对）。
# selfcheck 读它决定 consistent：audited=NO → consistent=NO + 页面红字"部署提交未推送，报告不可外部审计"。
# REMOTE_AUDIT=false 可显式关闭（反证/桩测场景）。
if [ "$JOB" = "selfcheck" ] && [ -f "$SCRIPT_DIR/check-remote-audit.sh" ] \
   && [ "${REMOTE_AUDIT:-true}" != "false" ]; then
  echo "=== [pre-hook] 同源可审计检查（本地 HEAD tree vs 远端分支 tree）==="
  bash "$SCRIPT_DIR/check-remote-audit.sh" || echo "⚠ [pre-hook] 远端审计 FAIL（consistent 将判 NO + 红字）"
fi
CJ=/tmp/jt.cookie; rm -f "$CJ"
CRUMB_JSON="$(curl -sS --noproxy '*' -c "$CJ" -u "$U:$P" "$JURL/crumbIssuer/api/json")"
CRUMB="$(printf '%s' "$CRUMB_JSON" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("crumb",""))' 2>/dev/null)"
[[ -n "$CRUMB" ]] || { echo "crumb 失败" >&2; exit 2; }
api() { curl -sgS --noproxy '*' -u "$U:$P" "$1"; }
# 记录触发前最大 build number
before="$(api "$JURL/job/$JOB/api/json?tree=lastBuild[number]" | python3 -c 'import sys,json;d=json.load(sys.stdin);print((d.get("lastBuild") or {}).get("number",0))' 2>/dev/null || echo 0)"
# m3.0.6 T3（E3）：verify-all 实跑暴露的真实 bug——参数化 Job（如 verify-dnsmasq 有 SERVICE 参数）
#   必须走 buildWithParameters，无参数 Job 走 build；走错端点 → 400。这里探测参数定义选端点，
#   并对 400 做一次端点回退，兼容两类 Job（此前 M3.0.5 只做桩测试，未真跑，故未暴露）。
has_params="$(api "$JURL/job/$JOB/api/json?tree=property[parameterDefinitions[name]]" \
  | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin)
    print("1" if any(p.get("parameterDefinitions") for p in d.get("property",[])) else "0")
except Exception:
    print("0")' 2>/dev/null)"
# M3.0.7 T1（F1）：把本轮 run_id 作为构建参数传给 selfcheck，供 Jenkinsfile 比对信号身份。
# 参数化 Job 走 buildWithParameters?QUERY，非参数化 Job 忽略该参数（仅 selfcheck 需要）。
if [ "$JOB" = "selfcheck" ] && [ -n "$SELFCHECK_RUN_ID" ]; then
  QUERY="${QUERY:+$QUERY&}SELFCHECK_RUN_ID=$SELFCHECK_RUN_ID"
fi
if [ "$has_params" = "1" ]; then
  turl="$JURL/job/$JOB/buildWithParameters"; [ -n "$QUERY" ] && turl="$turl?$QUERY"
else
  turl="$JURL/job/$JOB/build"; [ -n "$QUERY" ] && turl="$JURL/job/$JOB/buildWithParameters?$QUERY"
fi
code="$(curl -sS --noproxy '*' -o /dev/null -w '%{http_code}' -b "$CJ" -u "$U:$P" -X POST -H "Jenkins-Crumb: $CRUMB" "$turl")"
# 端点选错（400）时回退到另一端点一次
if [ "$code" = "400" ]; then
  fallback="$JURL/job/$JOB/build"; [ "$has_params" = "1" ] && fallback="$JURL/job/$JOB/buildWithParameters"
  code="$(curl -sS --noproxy '*' -o /dev/null -w '%{http_code}' -b "$CJ" -u "$U:$P" -X POST -H "Jenkins-Crumb: $CRUMB" "$fallback")"
fi
echo "trigger=$code (before=$before, params=$has_params)"
[[ "$code" == 201 || "$code" == 302 ]] || exit 3
n=""
for i in $(seq 1 45); do
  cur="$(api "$JURL/job/$JOB/api/json?tree=lastBuild[number,building]" | python3 -c 'import sys,json;d=json.load(sys.stdin);b=d.get("lastBuild") or {};print(b.get("number",0),b.get("building"))' 2>/dev/null)"
  num="$(echo "$cur" | awk '{print $1}')"; bld="$(echo "$cur" | awk '{print $2}')"
  if [ -n "$num" ] && [ "$num" -gt "$before" ] 2>/dev/null; then n="$num"; break; fi
  sleep 2
done
[[ -n "$n" ]] || { echo "未等到新构建" >&2; echo "result: TIMEOUT"; exit 5; }
echo "build #$n (wait_limit=${TIMEOUT_MIN}min / ${WAIT_N} polls)"
timed_out=1
for i in $(seq 1 "$WAIT_N"); do
  st="$(api "$JURL/job/$JOB/$n/api/json?tree=building,result,duration" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("building"),d.get("result"),d.get("duration",0))' 2>/dev/null)"
  if [ "${st%% *}" = "False" ]; then timed_out=0; break; fi
  sleep 3
done
if [ "$timed_out" -ne 0 ]; then
  echo "result: TIMEOUT (等待超过 ${TIMEOUT_MIN}min，build #$n 仍在运行)"
  echo "=== console (tail 40) ==="
  api "$JURL/job/$JOB/$n/consoleText" | tail -40
  exit 5
fi
echo "result: $st"
echo "=== console (tail 40) ==="
api "$JURL/job/$JOB/$n/consoleText" | tail -40
