#!/usr/bin/env bash
# reports-path.sh —— M3.0.7 T3（F3）：报告卷宿主路径单一解析入口。
#
# 背景（F3）：auto-backup-check.sh 与 coverage-signal.sh 各自硬编码了
#   /ags/workbuddy-data/docker-main/volumes/orgflow-minimal_selfcheck_reports/_data。
#   docker root 或卷名一变就静默写丢，报告只显示 unknown，无人发现。
# 本库提供唯一解析函数 resolve_reports_host()，优先级：
#   1) SELFCHECK_REPORTS_HOST 环境变量（非空即用，便于测试/自定义卷位置）；
#   2) docker volume inspect orgflow-minimal_selfcheck_reports --format '{{.Mountpoint}}'；
#   3) 两者都失败 → 明确报错并返回非 0（调用方必须中止，不静默写丢）。
#
# 用法：
#   - 被 source 后调用：source scripts/lib/reports-path.sh && REPORTS_HOST="$(resolve_reports_host)" || exit 1
#   - 直接执行打印路径：bash scripts/lib/reports-path.sh
# 注意：错误信息一律写 stderr；成功只向 stdout 打印一行绝对路径，便于命令替换捕获。
set -uo pipefail

resolve_reports_host() {
  if [ -n "${SELFCHECK_REPORTS_HOST:-}" ]; then
    printf '%s\n' "$SELFCHECK_REPORTS_HOST"
    return 0
  fi
  local mp rc
  mp="$(docker volume inspect orgflow-minimal_selfcheck_reports --format '{{.Mountpoint}}' 2>/dev/null)"
  rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$mp" ] && [ "$mp" != "null" ]; then
    printf '%s\n' "$mp"
    return 0
  fi
  printf '✗ 报告卷路径解析失败：SELFCHECK_REPORTS_HOST 未设置，且 docker volume inspect orgflow-minimal_selfcheck_reports 失败（rc=%s）。不静默写丢，请显式设置路径或修复卷。\n' "$rc" >&2
  return 1
}

# 直接执行时打印解析结果；被 source 时仅定义函数，不产生输出。
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  resolve_reports_host || exit 1
fi
