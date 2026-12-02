#!/usr/bin/env bash
# check-selfcheck.sh —— 自检清单门禁（M2.4 Phase3，防止新增服务/Job 不进清单）
#
# 断言：
#   1. checks.tsv 表头固定 7 列（id/kind/target/title/what/expect/timeout），每行 7 列；
#   2. id 唯一；
#   3. kind=job 的 target 都能在 config/jenkins/jobs/*.groovy 生成（含 verify-${svc} 展开）；
#   4. 反向：所有 verify-* Job（除已在清单的）必须出现在 checks.tsv，否则 fail。
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
TSV="ci/selfcheck/checks.tsv"
rc=0

[[ -f "$TSV" ]] || { echo "✗ 缺 $TSV" >&2; exit 1; }

# ---- 1. 表头/列数 ----
header="$(head -1 "$TSV")"
want_hdr=$'id\tkind\ttarget\ttitle\twhat\texpect\ttimeout'
[[ "$header" == "$want_hdr" ]] || { echo "✗ 表头不符: $header" >&2; rc=1; }
n=0
while IFS=$'\t' read -r id kind target title what expect timeout extra; do
  [[ "$id" == "id" ]] && continue  # 表头
  [[ -n "$extra" ]] && { echo "✗ id=$id 列数>7" >&2; rc=1; }
  for f in "$id" "$kind" "$target" "$title" "$what" "$expect" "$timeout"; do
    if [[ -z "$f" ]]; then echo "✗ id=$id 有空列" >&2; rc=1; break; fi
  done
  n=$((n+1))
done < "$TSV"

# ---- 2. id 唯一 ----
dup="$(awk -F'\t' 'NR>1{print $1}' "$TSV" | sort | uniq -d)"
[[ -z "$dup" ]] || { echo "✗ id 重复: $dup" >&2; rc=1; }

# ---- 3. target 必须能被 Job DSL 生成 ----
# 收集所有 pipelineJob("...") 字面名 + verify-service.groovy 的 services 数组展开
jobs_file="$(mktemp)"
{
  grep -rhoE 'pipelineJob\(["'"'"'][^"'"'"']+["'"'"']\)' config/jenkins/jobs/*.groovy \
    | sed -E 's/pipelineJob\(["'"'"']([^"'"'"']+)["'"'"']\)/\1/'
  # 展开 verify-service.groovy 的 services 数组 → verify-<svc>
  svc_line="$(grep -E '^def services = \[' config/jenkins/jobs/verify-service.groovy || true)"
  if [[ -n "$svc_line" ]]; then
    for svc in $(echo "$svc_line" | grep -oE "'[a-z][a-z-]*'" | tr -d "'"); do
      echo "verify-${svc}"
    done
  fi
} | sort -u > "$jobs_file"

while IFS=$'\t' read -r id kind target title what expect timeout; do
  [[ "$id" == "id" ]] && continue
  [[ "$kind" == "job" ]] || continue
  grep -qxF "$target" "$jobs_file" || { echo "✗ target 无对应 Job: $target (id=$id)" >&2; rc=1; }
done < "$TSV"

# ---- 4. 反向：每个 verify-* Job 必须在清单 ----
# P2-1：按第 3 列整字段相等匹配（原 grep -qF 子串匹配会让 verify-cgit 被 verify-cgit-smart-http 顶替）。
# m3.0.3 T2：verify-restore-drill 已从自检清单移除（演练改封版人工把关），豁免反向登记检查。
while read -r job; do
  [[ "$job" == verify-* ]] || continue
  [[ "$job" == *'${'* ]] && continue  # 跳过未展开的模板字面 verify-${svc}
  [[ "$job" == "verify-restore-drill" ]] && continue  # m3.0.3 T2 豁免
  awk -F'\t' -v t="$job" 'NR>1 && $3==t{found=1} END{exit found?0:1}' "$TSV" \
    || { echo "✗ Job $job 未登记进 checks.tsv（第3列整字段匹配）" >&2; rc=1; }
done < "$jobs_file"

rm -f "$jobs_file"

# ---- 5. m2.5.3 P2-2：报告/证据的 result 字段非空门禁 ----
# 5a. quota-guard.sh 必须写总体 result 字段（PASS/FAIL/WARN），否则机器消费者读到 null。
if ! grep -q 'result=' scripts/quota-guard.sh || ! grep -q 'result\\"' scripts/quota-guard.sh; then
  echo "✗ scripts/quota-guard.sh 未写 result 字段（m2.5.3 P2-2）" >&2; rc=1
fi
# 5b. selfcheck 报告生成脚本必须把 result/mechanism 写进 JSON（页面总判同口径 + 机制可见）。
if ! grep -q '"mechanism"' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck.Jenkinsfile 未写 mechanism 字段（m2.5.3 P0-2）" >&2; rc=1
fi
# 5c. guard-quota-alive 行必须登记（防假绿机制无自检项）。
awk -F'\t' 'NR>1 && ($1=="guard-quota-alive"){f=1} END{exit f?0:1}' "$TSV" \
  || { echo "✗ checks.tsv 缺 guard-quota-alive 行（m2.5.3 P0-2）" >&2; rc=1; }
# 5d. m2.5.4 P2-1：报告 buildJson 必须同时输出 result 与 overall（同值），
#     机器消费方按 result 读；缺一即 fail（运行时"两者相等"在验收用 jq 实测）。
if ! grep -q '"result":"' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '"overall":"' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck.Jenkinsfile buildJson 未同时输出 result/overall 字段（m2.5.4 P2-1）" >&2; rc=1
fi
# 5e. m2.5.4 P0-2：verify-quota-refresh 必须含 instances 判据，否则双实例不可观测。
if ! grep -q 'instances' ci/jenkins/pipelines/verify-quota-refresh.Jenkinsfile \
   || ! grep -q 'pidfile_pid' ci/jenkins/pipelines/verify-quota-refresh.Jenkinsfile; then
  echo "✗ verify-quota-refresh.Jenkinsfile 缺 instances/pidfile_pid 判据（m2.5.4 P0-2）" >&2; rc=1
fi
# 5f. m3.0.1 T2：verify-backup 四项断言关键字齐全（sh exit 非零即 FAILURE，无需脚本内写 currentBuild），
#     且 checks.tsv 必须登记 data-backup 行（自检 21 项）。
if ! grep -q 'total_volumes' ci/jenkins/pipelines/verify-backup.Jenkinsfile \
   || ! grep -q 'exit_code' ci/jenkins/pipelines/verify-backup.Jenkinsfile \
   || ! grep -q 'sha256sum -c' ci/jenkins/pipelines/verify-backup.Jenkinsfile; then
  echo "✗ verify-backup.Jenkinsfile 缺四项断言关键字（m3.0.1 T2）" >&2; rc=1
fi
awk -F'\t' 'NR>1 && ($1=="data-backup"){f=1} END{exit f?0:1}' "$TSV" \
  || { echo "✗ checks.tsv 缺 data-backup 行（m3.0.1 T2）" >&2; rc=1; }
# m3.0.4 T1：备份单一入口 backup-run.sh + 状态同源断言 f + 无 03:30/run 常驻（F1/F2/F3/F4）。
if [ ! -f scripts/backup-run.sh ]; then
  echo "✗ 缺 scripts/backup-run.sh（m3.0.4 T1 备份唯一入口）" >&2; rc=1
fi
if ! grep -q 'backup-run.sh' Makefile || ! grep -q 'backup-run.sh' up.sh; then
  echo "✗ Makefile 或 up.sh 未改调 backup-run.sh（m3.0.4 T1）" >&2; rc=1
fi
if ! grep -q 'status.backup' ci/jenkins/pipelines/verify-backup.Jenkinsfile \
   || ! grep -q 'finished_at' ci/jenkins/pipelines/verify-backup.Jenkinsfile; then
  echo "✗ verify-backup.Jenkinsfile 缺断言 f（status.backup 同源/finished_at 时间差，m3.0.4 T1/F2）" >&2; rc=1
fi
if grep -q '03:30' scripts/backup-daemon.sh || grep -qE '^[[:space:]]*run\)' scripts/backup-daemon.sh; then
  echo "✗ backup-daemon.sh 仍有 03:30 或 run 常驻分支（m3.0.4 T1/F3）" >&2; rc=1
fi
# m3.0.3 T2：verify-restore-drill 字段化断言（不 grep 中文文案，E5）+ 无 26h 判红。
if ! grep -q 'drill.result' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile \
   || ! grep -q 'P_open' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile \
   || ! grep -q 'P_total' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile \
   || ! grep -q 'backup_sha256' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile \
   || ! grep -q "age_h" ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile; then
  echo "✗ verify-restore-drill.Jenkinsfile 缺字段化断言（P_open/P_total/backup_sha256/age_h，m3.0.3 T2）" >&2; rc=1
fi
# m3.0.3 T2：不得出现 26h 判红（年龄仅信息字段）。
if grep -qE '结果过期|新鲜度.*判红|age_h.*-le 26|age.*-gt 26' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile; then
  echo "✗ verify-restore-drill.Jenkinsfile 仍有 26h 判红（m3.0.3 T2 要求年龄仅信息字段）" >&2; rc=1
fi
# m3.0.4 T2：mode 只保留 full（删 quick 空承诺）+ 时间字段（打印不判红）+ F5 失败路径 backup 不写字面 latest。
if grep -qE 'quick\|full|mode=quick|\bquick\b.*fail' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile \
   || grep -qE '^[^#]*DRILL_MODE=' scripts/drill-up.sh; then
  echo "✗ 仍存在 quick 允许项或 DRILL_MODE 赋值（m3.0.4 T2/F6：mode 只保留 full）" >&2; rc=1
fi
if ! grep -q 'started_at' scripts/drill-up.sh || ! grep -q 'duration_sec' ci/jenkins/pipelines/verify-restore-drill.Jenkinsfile; then
  echo "✗ 缺 started_at/duration_sec 时间字段（m3.0.4 T2）" >&2; rc=1
fi
if grep -qE '"backup":"\$\{BACKUP:-latest\}"' scripts/drill-up.sh; then
  echo "✗ drill 失败路径 backup 仍写字面 latest（m3.0.4 T2/F5）" >&2; rc=1
fi
# m3.0.4 T3：手动一键巡检 verify-all（存在 + Makefile target + 不注册 cron）。
if [ ! -f scripts/verify-all.sh ] || ! grep -q '^verify-all:' Makefile; then
  echo "✗ 缺 scripts/verify-all.sh 或 Makefile verify-all target（m3.0.4 T3）" >&2; rc=1
fi
# verify-all 不得注册定时调度（无 crontab/systemd timer 写入）
if grep -qE 'crontab|systemctl.*enable|OnCalendar' scripts/verify-all.sh; then
  echo "✗ verify-all.sh 含调度注册（m3.0.4 T3：手动执行，不注册 cron）" >&2; rc=1
fi
# m3.0.3 T2：checks.tsv 必须已删除 data-drill 行（自检恢复 21 项）。
awk -F'\t' 'NR>1 && ($1=="data-drill"){f=1} END{exit f?1:0}' "$TSV" \
  || { echo "✗ checks.tsv 仍有 data-drill 行（m3.0.3 T2 要求删除，恢复 21 项）" >&2; rc=1; }
# m3.0.3 T1/T6：Job DSL 不得有生效的长周期 cron（H 2/3/4）；排除注释行（行首 // 后含 cron 字样的说明）。
active_cron="$(grep -rnE "cron\('H [234] " config/jenkins/jobs/*.groovy | grep -v '//' || true)"
if [ -n "$active_cron" ]; then
  echo "✗ Job DSL 仍有每日/每周长定时 cron（m3.0.3 T1/T6 要求删除）：$active_cron" >&2; rc=1
fi
# 5g. m3.0.1 T4：报告与代码同源字段门禁；m3.0.2 T6：真校验 deployTag/tagCommit + consistent 口径。
if ! grep -q 'deployedHead' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'consistent' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'report-consistency' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ 缺报告同源字段（deployedHead/consistent/report-consistency，m3.0.1 T4）" >&2; rc=1
fi
if ! grep -q 'deployTag' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'tagCommit' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'describe --tags --exact-match HEAD' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'tagCommitLocal != ' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ 缺报告同源真校验字段（deployTag/tagCommit/tagCommitLocal/describe --tags --exact-match，m3.0.2 T6 / m3.0.10 T1）" >&2; rc=1
fi
if ! grep -q 'deployTag' ci/jenkins/pipelines/verify-status-page.Jenkinsfile \
   || ! grep -q 'tagCommit' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ verify-status-page 缺 deployTag/tagCommit 断言（m3.0.2 T6）" >&2; rc=1
fi

# m3.0.5 T2（D1）：报告时效字段 + HTML 过期标记 + verify-status-page 时效断言。
if ! grep -q 'generated_at' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'generator' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'data-generated-at' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -qE '数据已过期|超过 6 小时视为过期' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck.Jenkinsfile 缺报告时效字段/过期标记（generated_at/generator/过期标记，m3.0.5 T2 / m3.0.6 T5）" >&2; rc=1
fi
if ! grep -q 'report-freshness' ci/jenkins/pipelines/verify-status-page.Jenkinsfile \
   || ! grep -q 'generated_at' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ verify-status-page 缺报告时效断言（report-freshness/generated_at，m3.0.5 T2）" >&2; rc=1
fi

# m3.0.5 T3（D3）：结果变量必须在 trap 前初始化 + write_result set -u 兜底。
# 门禁用行序断言：STARTED_AT 赋值行号 < trap 行号；write_result 内出现 ${...:-} 兜底。
sc_trap_line="$(grep -n "^trap 'rc=" scripts/drill-up.sh | head -1 | cut -d: -f1)"
sc_start_line="$(grep -n '^STARTED_AT=' scripts/drill-up.sh | head -1 | cut -d: -f1)"
if [ -z "$sc_trap_line" ] || [ -z "$sc_start_line" ] || [ "$sc_start_line" -ge "$sc_trap_line" ]; then
  echo "✗ drill-up.sh STARTED_AT 未在 trap 前初始化（m3.0.5 T3，start=${sc_start_line:-无} trap=${sc_trap_line:-无}）" >&2; rc=1
fi
if ! grep -q '\${RESULT_FIELDS:-}' scripts/drill-up.sh \
   || ! grep -q '\${STARTED_AT:-}' scripts/drill-up.sh \
   || ! grep -q '\${RESULT_BACKUP:-unknown}' scripts/drill-up.sh; then
  echo "✗ drill-up.sh write_result 缺 set -u 兜底（m3.0.5 T3）" >&2; rc=1
fi

# m3.0.5 T4（D4）：verify-all 读 timeout 列 + trigger 接受超时参数 + FAIL(timeout)。
if ! grep -q 'FAIL(timeout)' scripts/verify-all.sh \
   || ! grep -q '"$tmin"' scripts/verify-all.sh; then
  echo "✗ verify-all.sh 缺 timeout 透传/FAIL(timeout)（m3.0.5 T4）" >&2; rc=1
fi
if ! grep -q 'TIMEOUT_MIN' scripts/jenkins-trigger.sh \
   || ! grep -q 'result: TIMEOUT' scripts/jenkins-trigger.sh \
   || ! grep -q 'exit 5' scripts/jenkins-trigger.sh; then
  echo "✗ jenkins-trigger.sh 缺超时参数/result: TIMEOUT/exit 5（m3.0.5 T4）" >&2; rc=1
fi

# m3.0.5 T5（D5）：backup-run.sh 调 verify 透传 BACKUP_ROOT。
if ! grep -q 'BACKUP_ROOT="$ROOT" BACKUP_VERIFY_NO_STATUS=1' scripts/backup-run.sh; then
  echo "✗ backup-run.sh 调 backup-verify 未透传 BACKUP_ROOT（m3.0.5 T5）" >&2; rc=1
fi

# 口径：checks.tsv 数据行=23（含默认 EXCLUDE 的 feat-review-flow），selfcheck selected=22（报告 total）。
# m3.0.3 T2 删 data-drill 恢复基线 22 行；m3.0.8 T2 新增 guard-host-storage → 23 行/自检 22 项。
if [[ "$n" -ne 23 ]]; then
  echo "✗ checks.tsv 数据行=$n != 23（m3.0.8 T2 加 guard-host-storage 后应为 23 行，报告 selected=22 项）" >&2; rc=1
fi
# m3.0.6 T1（E1）：自检前备份补跑（宿主钩子 + 信号 + backup_auto 字段 + FAIL 拉红，非定时器）。
if [ ! -f scripts/auto-backup-check.sh ] \
   || ! grep -q 'backup-run.sh' scripts/auto-backup-check.sh \
   || ! grep -q 'AUTO_BACKUP' scripts/jenkins-trigger.sh; then
  echo "✗ 缺自检前备份补跑钩子（auto-backup-check.sh / jenkins-trigger AUTO_BACKUP，m3.0.6 T1）" >&2; rc=1
fi
if ! grep -q 'backup_auto' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -qE "backupAuto = 'FAIL\(" ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q "overall = 'FAIL'" ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 缺 backup_auto 字段/FAIL 拉红（m3.0.6 T1 / m3.0.9 T5 文案）" >&2; rc=1
fi

# m3.0.6 T2（E2）：覆盖矩阵（信号 + HTML 三行 + 边界文案 + verify-status-page 断言）。
if [ ! -f scripts/coverage-signal.sh ] \
   || ! grep -q 'coverage-signal.sh' scripts/jenkins-trigger.sh \
   || ! grep -q '覆盖矩阵' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '总判 PASS 仅代表 22 项' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ 缺覆盖矩阵实现（coverage-signal.sh / HTML 三行 / 边界文案，m3.0.6 T2 / m3.0.8 22 项）" >&2; rc=1
fi
if ! grep -q 'report-coverage' ci/jenkins/pipelines/verify-status-page.Jenkinsfile \
   || ! grep -q '覆盖矩阵' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ verify-status-page 缺 report-coverage 断言（m3.0.6 T2）" >&2; rc=1
fi

# m3.0.6 T3（E3）：verify-all 实跑暴露的参数化 Job 触发端点 bug——jenkins-trigger 探测参数定义选端点 + 400 回退。
if ! grep -q 'parameterDefinitions' scripts/jenkins-trigger.sh \
   || ! grep -q 'buildWithParameters' scripts/jenkins-trigger.sh \
   || ! grep -q '"$code" = "400"' scripts/jenkins-trigger.sh; then
  echo "✗ jenkins-trigger.sh 缺参数化 Job 端点选择/400 回退（m3.0.6 T3：verify-all 实跑修复）" >&2; rc=1
fi

# m3.0.6 T5（E4）：新鲜度阈值 6h + 文案。
if ! grep -q 'h>6' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '超过 6 小时视为过期' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '超过 6 小时视为过期' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ 新鲜度阈值未收紧到 6h（h>6 / 6h 文案，m3.0.6 T5）" >&2; rc=1
fi

# m3.0.7 T1（F1）：信号带身份与时效（sig=1/run_id/ts + STALE 判定 + run_id 参数）。
if [ ! -f scripts/lib/reports-path.sh ] \
   || ! grep -q 'sig=1' scripts/auto-backup-check.sh \
   || ! grep -q 'sig=1' scripts/coverage-signal.sh \
   || ! grep -q 'run_id' scripts/jenkins-trigger.sh \
   || ! grep -q 'SELFCHECK_RUN_ID' config/jenkins/jobs/selfcheck.groovy \
   || ! grep -q 'STALE' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '> 900' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ 缺信号身份/时效实现（sig=1/run_id/ts/STALE/SELFCHECK_RUN_ID，m3.0.7 T1）" >&2; rc=1
fi
# m3.0.7 T2（F2）：信号移入 .internal/ + Caddy dotfile 404（两份配置同步）+ verify 断言。
if ! grep -q '\.internal/' scripts/auto-backup-check.sh \
   || ! grep -q '\.internal/' scripts/coverage-signal.sh \
   || ! grep -q 'path_regexp' config/Caddyfile \
   || ! grep -q 'reportsDotfile' services/router/server.py \
   || ! grep -q 'report-signal-hidden' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ 缺信号隐藏实现（.internal/ + Caddy path_regexp 404 + report-signal-hidden，m3.0.7 T2）" >&2; rc=1
fi
# m3.0.7 T3（F3）：报告卷路径自动解析，两个脚本共用 lib，不得硬编码旧绝对路径。
if ! grep -q 'resolve_reports_host' scripts/lib/reports-path.sh \
   || ! grep -q 'docker volume inspect' scripts/lib/reports-path.sh \
   || ! grep -q 'SELFCHECK_REPORTS_HOST' scripts/lib/reports-path.sh \
   || ! grep -q 'lib/reports-path.sh' scripts/auto-backup-check.sh \
   || ! grep -q 'lib/reports-path.sh' scripts/coverage-signal.sh; then
  echo "✗ 缺报告卷路径自动解析（reports-path.sh + 两脚本共用，m3.0.7 T3）" >&2; rc=1
fi
if grep -q '/ags/workbuddy-data' scripts/auto-backup-check.sh scripts/coverage-signal.sh; then
  echo "✗ 信号脚本仍有硬编码 /ags/workbuddy-data 路径（m3.0.7 T3）" >&2; rc=1
fi
# m3.0.7 T4（F4）：采集时间列 + 24h 陈旧（信号 collected_at + 报告陈旧文案 + verify 断言）。
if ! grep -q 'collected_at' scripts/coverage-signal.sh \
   || ! grep -q 'coverage_collected_at' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '采集时间' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '陈旧' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '采集时间' ci/jenkins/pipelines/verify-status-page.Jenkinsfile \
   || ! grep -qE '超过 24 小时标注|不设时间红线、不判红' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ 缺采集时间/陈旧实现（collected_at + 采集时间列 + 24h 陈旧，m3.0.7 T4）" >&2; rc=1
fi

# m3.0.8 T2（G2）：宿主底盘检查（check-host-storage.sh + verify-host-storage Job + checks.tsv + up.sh 前置）。
if [ ! -f scripts/check-host-storage.sh ] \
   || ! grep -q 'DockerRootDir\|Docker Root Dir\|docker info' scripts/check-host-storage.sh \
   || ! grep -q 'MIN_FREE_PCT\|df -P' scripts/check-host-storage.sh \
   || ! grep -q 'tailscaled\|tailscale status' scripts/check-host-storage.sh \
   || ! grep -q '哨兵路径\|.dockerd' scripts/check-host-storage.sh \
   || ! grep -q 'host_storage.signal' scripts/check-host-storage.sh \
   || ! grep -q 'check-host-storage.sh' scripts/jenkins-trigger.sh \
   || ! grep -q 'check-host-storage.sh' up.sh; then
  echo "✗ 缺宿主底盘检查实现（check-host-storage.sh + 三断言 + 哨兵指引 + 信号 + up.sh 前置，m3.0.8 T2）" >&2; rc=1
fi
if [ ! -f ci/jenkins/pipelines/verify-host-storage.Jenkinsfile ] \
   || [ ! -f config/jenkins/jobs/verify-host-storage.groovy ] \
   || ! grep -q 'host_storage.signal' ci/jenkins/pipelines/verify-host-storage.Jenkinsfile \
   || ! grep -q 'status=PASS\|status.*PASS' ci/jenkins/pipelines/verify-host-storage.Jenkinsfile; then
  echo "✗ 缺 verify-host-storage Job（Jenkinsfile/groovy + 信号判定，m3.0.8 T2）" >&2; rc=1
fi
awk -F'\t' 'NR>1 && ($1=="guard-host-storage"){f=1} END{exit f?0:1}' "$TSV" \
  || { echo "✗ checks.tsv 缺 guard-host-storage 行（m3.0.8 T2，自检 22 项）" >&2; rc=1; }

# m3.0.8 T3（G3）：同源可审计——check-remote-audit.sh 做 tree 比对，selfcheck 读信号判 consistent + 红字，up.sh 前置拒绝。
if [ ! -f scripts/check-remote-audit.sh ] \
   || ! grep -q 'ls-remote' scripts/check-remote-audit.sh \
   || ! grep -q 'cat-file -e' scripts/check-remote-audit.sh \
   || ! grep -q 'rev-parse HEAD^{tree}' scripts/check-remote-audit.sh \
   || ! grep -q 'remote_audit.signal' scripts/check-remote-audit.sh \
   || ! grep -q 'check-remote-audit.sh' scripts/jenkins-trigger.sh; then
  echo "✗ 缺远端可审计实现（check-remote-audit.sh + tree 比对 + 信号 + pre-hook，m3.0.8 T3）" >&2; rc=1
fi
if ! grep -q 'remote_audit.signal' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q "audited == 'YES'" ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '部署提交未推送' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'audit_hint' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 缺远端审计判定/未推送红字（m3.0.8 T3 / m3.0.10 T1）" >&2; rc=1
fi
if ! grep -q 'check-remote-audit.sh' up.sh \
   || ! grep -q '未推送\|先 push\|拒绝' up.sh; then
  echo "✗ up.sh 缺 HEAD 已推送前置/拒绝提示（m3.0.8 T3）" >&2; rc=1
fi

# m3.0.8 T4（G4）：覆盖矩阵按行时间——review_ts/drill_ts 信号 + 报告两行各自渲染。
if ! grep -q 'review_ts' scripts/coverage-signal.sh \
   || ! grep -q 'drill_ts' scripts/coverage-signal.sh \
   || ! grep -q 'review_ts' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'drill_ts' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'coverage_review_ts' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'coverage_drill_ts' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ 缺覆盖矩阵按行时间（review_ts/drill_ts 信号+报告字段，m3.0.8 T4）" >&2; rc=1
fi

# m3.0.9 T1（H1）：报告写清 remote_sha/audit_mode；tag deref == remote_sha 断言；顶部 audit 行。
if ! grep -q 'audit_mode' scripts/check-remote-audit.sh \
   || ! grep -q 'ls-remote --tags' scripts/check-remote-audit.sh \
   || ! grep -q 'tag_deref' scripts/check-remote-audit.sh; then
  echo "✗ check-remote-audit.sh 缺 audit_mode/tag deref 断言（m3.0.9 T1）" >&2; rc=1
fi
if ! grep -q 'audit_line' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'audit_remote_sha' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'audit_mode' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 缺 audit 行/字段（m3.0.9 T1）" >&2; rc=1
fi
# m3.0.9 T3（H3）：verify-host-storage 成功写 HOST_OK description；T4（H4）：陈旧写 HOST_STALE→WARN。
if ! grep -q 'HOST_OK' ci/jenkins/pipelines/verify-host-storage.Jenkinsfile \
   || ! grep -q 'HOST_STALE' ci/jenkins/pipelines/verify-host-storage.Jenkinsfile \
   || ! grep -q 'currentBuild.description' ci/jenkins/pipelines/verify-host-storage.Jenkinsfile; then
  echo "✗ verify-host-storage 缺 HOST_OK/HOST_STALE description（m3.0.9 T3/T4）" >&2; rc=1
fi
if ! grep -q 'HOST_STALE' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q "row.result = 'WARN'" ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 缺 HOST_STALE→WARN 降级（m3.0.9 T4）" >&2; rc=1
fi

# m3.0.9 T5（H5）：判据"多久没备份"→"这次起来验过没有"。
# up.sh full 启动前无条件补跑 backup-run.sh + 写 .startup-anchor，删 26h 判断。
if ! grep -q 'startup_backup_verify' up.sh \
   || ! grep -q '\.startup-anchor' up.sh \
   || ! grep -q 'verify.ok=true' up.sh; then
  echo "✗ up.sh 缺启动前无条件备份验证/.startup-anchor（m3.0.9 T5）" >&2; rc=1
fi
if grep -qE 'age_h.*-gt 26|阈值 26h|age=\$\{age_h\}h >26h' up.sh; then
  echo "✗ up.sh 仍有 26h 时间判据（m3.0.9 T5 要求删）" >&2; rc=1
fi
# auto-backup-check.sh 删 20h 判据（保留手动 --run 入口）。
if grep -qE '^THRESHOLD_H=|^AUTO_BACKUP_AGE_H=|age_h.*-le.*[^0-9]20' scripts/auto-backup-check.sh; then
  echo "✗ auto-backup-check.sh 仍有 20h 判据（m3.0.9 T5）" >&2; rc=1
fi
if ! grep -q 'finished_at' scripts/auto-backup-check.sh; then
  echo "✗ auto-backup-check.sh 未读 status.json finished_at（m3.0.9 T5）" >&2; rc=1
fi
# verify-backup 删 26h 判红、加 .startup-anchor 断言（完整性维度保留）。
if grep -qE 'backup_age=\$\{age_h\}h.*max=26|备份年龄.*>26h' ci/jenkins/pipelines/verify-backup.Jenkinsfile; then
  echo "✗ verify-backup 仍有 26h 判红（m3.0.9 T5）" >&2; rc=1
fi
if ! grep -q '\.startup-anchor' ci/jenkins/pipelines/verify-backup.Jenkinsfile \
   || ! grep -q 'sha256sum -c' ci/jenkins/pipelines/verify-backup.Jenkinsfile; then
  echo "✗ verify-backup 缺启动锚点断言或丢完整性断言（m3.0.9 T5）" >&2; rc=1
fi
# 报告顶部两行事实陈述 + 演练/评审流不判红。
if ! grep -q 'backup: ' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'drill: ' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'backup_finished_at' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 缺 backup/drill 事实陈述行（m3.0.9 T5）" >&2; rc=1
fi

# m3.0.9 T2（H2）：ci/ 与 config/ 下不得再有"改由单独定时任务执行 / 单独定时跑"这类
# 与"全项目不设定时器"冲突的肯定性表述。否定说明（"不是定时任务"/"删…定时"）允许。
if grep -rnE '改由单独定时任务执行|单独定时(跑|执行|触发)|改走单独定时|由定时(任务)?执行' ci/ config/ 2>/dev/null | grep -vE '不是定时|删除.*定时|删.*定时|不设定时|禁.*定时'; then
  echo "✗ ci/config 仍有与'不设定时器'冲突的定时表述（m3.0.9 T2）" >&2; rc=1
fi
# m3.0.9 T2：heavyNote 文案必须含"不设定时器"且不得含旧文案。
if ! grep -q 'verify-all HEAVY=1 执行（不设定时器）' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck heavyNote 未改 m3.0.9 T2 文案（手动触发/HEAVY=1/不设定时器）" >&2; rc=1
fi

# m3.0.10 T1（H1/H2）：tagCommit 只认远端真源 audit_tag_deref，本地 rev-list 仅记 tagCommitLocal。
if ! grep -q 'tagCommitLocal' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'tagCommit = auditTagDeref' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q '"tagCommitLocal"' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 的 tagCommit 未取远端 deref / 缺 tagCommitLocal（m3.0.10 T1）" >&2; rc=1
fi
# consistent 三条件（audited / tag_deref==remote_sha / tree==remote tree），不得只剩 commit==tagCommit 自证。
if ! grep -q "audited == 'YES'" ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'auditTagDeref == auditRemoteSha' ci/jenkins/pipelines/selfcheck.Jenkinsfile \
   || ! grep -q 'localTree == auditRemoteTree' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck consistent 缺三条件（远端可核验）断言（m3.0.10 T1）" >&2; rc=1
fi
if grep -q 'commit == tagCommit && tagCommit' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck 仍有 commit==tagCommit 自证判据（m3.0.10 T2 要求移除）" >&2; rc=1
fi
# 页面只有一个权威 SHA（audit_sha），不得再出现旧的"deploy_tag（tag 指向 SHA）"双标题。
if grep -qF 'deploy_tag（tag 指向 SHA）' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck HTML 仍有旧 deploy_tag 行（m3.0.10 T1 要求单一权威 SHA）" >&2; rc=1
fi
if ! grep -qF 'audit_sha（GitHub 可查）' ci/jenkins/pipelines/selfcheck.Jenkinsfile; then
  echo "✗ selfcheck HTML 缺 audit_sha 权威行（m3.0.10 T1）" >&2; rc=1
fi
# m3.0.10 T2：up.sh 部署前置 tag 归一（fetch --tags --force + 以远端为准重建）。
if ! grep -q 'normalize_deploy_tag' up.sh \
   || ! grep -q 'fetch --tags --force' up.sh; then
  echo "✗ up.sh 缺部署 tag 归一（m3.0.10 T2）" >&2; rc=1
fi
# m3.0.10 T3：verify-status-page 必须断言 tagCommit==audit_tag_deref。
if ! grep -q 'audit_tag_deref' ci/jenkins/pipelines/verify-status-page.Jenkinsfile \
   || ! grep -q 'tagCommit.*audit_tag_deref\|tcommit.*atderef' ci/jenkins/pipelines/verify-status-page.Jenkinsfile; then
  echo "✗ verify-status-page 缺 tagCommit==audit_tag_deref 断言（m3.0.10 T3）" >&2; rc=1
fi

if [[ $rc -eq 0 ]]; then
  echo "✓ 自检清单门禁：${n} 项（表头/列/id 唯一/target 存在/verify-* 全覆盖/result+overall+mechanism+alive+instances/backup 断言字段；无 data-drill、无长定时 cron；m3.0.6 backup_auto/覆盖矩阵/6h 阈值；m3.0.7 信号身份时效/隐藏/路径解析/采集时间；m3.0.8 底盘检查/同源可审计/矩阵按行时间；m3.0.9 audit 行/定时文案清理；m3.0.10 tagCommit 远端真源/三条件 consistent/单一权威 SHA/tag 归一）"
fi
exit $rc
