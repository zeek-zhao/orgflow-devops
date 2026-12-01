#!/usr/bin/env bash
# check-remote-audit.sh —— M3.0.8 T3（G3）：同源可审计（宿主执行）
#
# 背景（G3）：报告 commit 取本地 git rev-parse HEAD，但 GitHub 远端分支经 REST API 重建，
# commit SHA 与本地不同（如 tag m3.0.7-signal-trust 远端 deref 477f781，本地功能提交 d804918），
# 导致 consistent=YES 只在服务器本地仓库成立，外部无法用该 SHA 审计。
#
# 判据（内容可审计，不依赖 SHA 精确相等）：
#   1) git ls-remote origin 取远端分支 SHA（只读，无需 token 写权限）；
#   2) git cat-file -e <remote_sha>^{commit} 确认远端提交对象在本地可达（已 fetch/API 重建入库）；
#   3) 本地 HEAD 的 tree == 远端提交的 tree → 内容一致，部署已推送 → audited=YES；
#      否则 audited=NO（本地有未推送提交，报告不可外部审计）。
#
# 反证：在服务器本地造一个未推送提交（tree 变化）→ audited=NO。
# 用途：
#   - jenkins-trigger.sh 在触发 selfcheck 前调用，写信号供 selfcheck 判定 consistent；
#   - up.sh 起栈前置调用，audited=NO 时拒绝部署并提示先 push。
#
# 用法:
#   bash scripts/check-remote-audit.sh                # 执行 + 写信号
#   CHECK_NO_SIGNAL=1 bash scripts/check-remote-audit.sh   # 只断言（up.sh 前置）
#   AUDIT_BRANCH=<branch> 覆盖分支名（默认当前分支）
#   SELFCHECK_REPORTS_HOST / SELFCHECK_RUN_ID 同宿主信号惯例。
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

BRANCH="${AUDIT_BRANCH:-$(git branch --show-current 2>/dev/null || echo '')}"
NO_SIGNAL="${CHECK_NO_SIGNAL:-0}"
rc=0; detail=""

fail() { echo "✗ $*"; detail="$1"; rc=1; }
pass() { echo "✓ $*"; }

local_tree="$(git rev-parse HEAD^{tree} 2>/dev/null || echo unknown)"
local_commit="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
echo "[remote-audit] branch=$BRANCH local_commit=$local_commit local_tree=$local_tree"

[ -n "$BRANCH" ] || { fail "无法获取分支名（detached HEAD？设 AUDIT_BRANCH）"; }

audited=NO
remote_sha="unknown"; remote_tree="unknown"
if [ "$rc" -eq 0 ]; then
  # git ls-remote 经代理偶发抖动（HTTP 000/超时），带 3 次重试避免误判（与 API 调用同口径）。
  for _try in 1 2 3; do
    remote_sha="$(timeout 25 git ls-remote origin "refs/heads/$BRANCH" 2>/dev/null | awk 'NR==1{print $1}')"
    [ -n "$remote_sha" ] && break
  done
  if [ -z "$remote_sha" ]; then
    fail "远端 origin/$BRANCH 不存在或 git ls-remote 失败（无法审计）"
  elif ! git cat-file -e "${remote_sha}^{commit}" 2>/dev/null; then
    # 远端 SHA 对象不在本地：尝试 fetch 一次（只读更新远端引用）
    echo "[remote-audit] fetch 远端提交对象..."
    timeout 40 git fetch --quiet origin "$BRANCH" 2>/dev/null || true
    git cat-file -e "${remote_sha}^{commit}" 2>/dev/null \
      || fail "远端提交 $remote_sha 对象不可达（fetch 后仍缺失）"
  fi
fi

if [ "$rc" -eq 0 ]; then
  remote_tree="$(git rev-parse "${remote_sha}^{tree}" 2>/dev/null || echo unknown)"
  echo "[remote-audit] remote_sha=$remote_sha remote_tree=$remote_tree"
  if [ "$local_tree" = "unknown" ] || [ "$remote_tree" = "unknown" ]; then
    fail "tree 解析失败（local=$local_tree remote=$remote_tree）"
  elif [ "$local_tree" = "$remote_tree" ]; then
    audited=YES
    pass "本地 HEAD 内容与远端 origin/$BRANCH 一致（tree=$local_tree），可外部审计"
  else
    fail "本地 HEAD tree=$local_tree != 远端 tree=$remote_tree（存在未推送提交，报告不可外部审计）；请先 push 到 origin/$BRANCH"
  fi
fi

if [ "$audited" = "YES" ]; then
  echo "✓ 同源可审计通过（branch=$BRANCH remote_sha=$remote_sha tree=$local_tree）"
else
  echo "✗ 同源可审计失败：部署提交未推送到 origin/$BRANCH，报告不可外部审计"
fi

# ---- 写信号（供 selfcheck 判定 consistent）----
if [ "$NO_SIGNAL" != "1" ]; then
  # shellcheck source=lib/reports-path.sh
  source "$REPO/scripts/lib/reports-path.sh"
  REPORTS_HOST="$(resolve_reports_host)" || exit 1
  SIGNAL="${1:-$REPORTS_HOST/.internal/.remote_audit.signal}"
  mkdir -p "$(dirname "$SIGNAL")"
  RUN_ID="${SELFCHECK_RUN_ID:-$(date -u +%s)-$$}"
  TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  printf 'sig=1|run_id=%s|ts=%s|audited=%s|local_tree=%s|remote_tree=%s|remote_sha=%s|detail=%s\n' \
    "$RUN_ID" "$TS" "$audited" "$local_tree" "$remote_tree" "$remote_sha" "${detail:-ok}" > "$SIGNAL"
  echo "[remote-audit] 信号 audited=$audited → $SIGNAL"
fi

exit "$rc"
