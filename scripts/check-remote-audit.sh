#!/usr/bin/env bash
# check-remote-audit.sh —— M3.0.8 T3（G3）/ M3.0.9 T1（H1）：同源可审计（宿主执行）
#
# 背景（G3）：报告 commit 取本地 git rev-parse HEAD，但 GitHub 远端分支经 REST API 重建，
# commit SHA 与本地不同（如 tag m3.0.7-signal-trust 远端 deref 477f781，本地功能提交 d804918），
# 导致 consistent=YES 只在服务器本地仓库成立，外部无法用该 SHA 审计。
#
# M3.0.9 T1（H1）——把"用哪个 SHA 审计"写清楚：
#   - 信号增 remote_sha / remote_tree / local_sha / audit_mode：
#       audit_mode=sha-equal  本地 HEAD == 远端分支 SHA（真推送，二者同一 SHA）；
#       audit_mode=tree-equal 本地 HEAD != 远端 SHA 但 tree 相等（API 重建场景，可用 remote_sha 审计）。
#   - 部署流程加固：tag 必须打在远端 sha 上。断言 git ls-remote --tags 得到的当前部署 tag
#     deref == remote_sha，否则 audited=NO（提示从远端重建 tag：git tag -a <tag> <remote_sha>）。
#     这样审核人用 tag 或 remote_sha 都能在 GitHub 上 git show 到真实提交。
#
# 判据：
#   1) git ls-remote origin 取远端分支 SHA（只读，无需 token 写权限）；
#   2) git cat-file -e <remote_sha>^{commit} 确认远端提交对象在本地可达（已 fetch/API 重建入库）；
#   3) 本地 HEAD 的 tree == 远端提交的 tree → 内容一致（audited=YES）；否则 audited=NO；
#   4) 当前部署 tag 的远端 deref == remote_sha → tag 可审计；否则 audited=NO。
#
# 反证：本地造未推送提交（tree 变化）→ audited=NO；把 tag 指到本地临时提交 → tag 断言 FAILURE。
# 用途：
#   - jenkins-trigger.sh 在触发 selfcheck 前调用，写信号供 selfcheck 判定 consistent + audit 行；
#   - up.sh 起栈前置调用，audited=NO 时拒绝部署并提示先 push。
#
# 用法:
#   bash scripts/check-remote-audit.sh                # 执行 + 写信号
#   CHECK_NO_SIGNAL=1 bash scripts/check-remote-audit.sh   # 只断言（up.sh 前置）
#   AUDIT_BRANCH=<branch> 覆盖分支名（默认当前分支）
#   AUDIT_TAG=<tag>       覆盖部署 tag 名（默认 m3.0-closure：M3.0.10 封版后部署 tag 即封版 tag；旧 tag m3.0.9-audit-sha 保留不移动）
#   TAG_DEREF_REQUIRED=0  仅测试用：跳过 tag deref 断言（生产恒为 1）
#   SELFCHECK_REPORTS_HOST / SELFCHECK_RUN_ID 同宿主信号惯例。
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

BRANCH="${AUDIT_BRANCH:-$(git branch --show-current 2>/dev/null || echo '')}"
AUDIT_TAG="${AUDIT_TAG:-m3.0-closure}"
TAG_REQUIRED="${TAG_DEREF_REQUIRED:-1}"
NO_SIGNAL="${CHECK_NO_SIGNAL:-0}"
rc=0; detail=""

fail() { echo "✗ $*"; detail="$1"; rc=1; }
pass() { echo "✓ $*"; }

local_tree="$(git rev-parse HEAD^{tree} 2>/dev/null || echo unknown)"
local_commit="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
echo "[remote-audit] branch=$BRANCH local_commit=$local_commit local_tree=$local_tree audit_tag=$AUDIT_TAG"

[ -n "$BRANCH" ] || { fail "无法获取分支名（detached HEAD？设 AUDIT_BRANCH）"; }

audited=NO
remote_sha="unknown"; remote_tree="unknown"; tag_deref="unknown"; audit_mode="unknown"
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
    # M3.0.9 T1：区分 sha-equal / tree-equal，供报告写明"用哪个 SHA 审计"
    if [ "$local_commit" = "$remote_sha" ]; then
      audit_mode="sha-equal"
      pass "本地 HEAD 就是远端提交 $remote_sha（sha-equal），可外部审计"
    else
      audit_mode="tree-equal"
      pass "本地 HEAD $local_commit 未推送，但内容与远端 $remote_sha 一致（tree-equal），可用 remote_sha 审计"
    fi
    audited=YES
  else
    fail "本地 HEAD tree=$local_tree != 远端 tree=$remote_tree（存在未推送提交，报告不可外部审计）；请先 push 到 origin/$BRANCH"
  fi
fi

# M3.0.9 T1：tag 必须打在远端 sha 上——远端 tag deref == remote_sha，否则 audited=NO。
if [ "$rc" -eq 0 ] && [ "$TAG_REQUIRED" = "1" ]; then
  # annotated tag 输出两行：tag object 行在前、^{} deref 行在后。必须优先取 ^{} 行，
  # 否则会把 tag object SHA 误当 deref → audited=NO（M3.0.9 实测修复）。
  # 轻量 tag 无 ^{} 行，回退取普通行。
  tag_lines=""
  for _try in 1 2 3; do
    tag_lines="$(timeout 25 git ls-remote --tags origin "refs/tags/$AUDIT_TAG*" 2>/dev/null)"
    [ -n "$tag_lines" ] && break
  done
  tag_deref="$(printf '%s\n' "$tag_lines" | grep -E "refs/tags/${AUDIT_TAG}\^\{\}$" | awk 'NR==1{print $1}')"
  if [ -z "$tag_deref" ]; then
    tag_deref="$(printf '%s\n' "$tag_lines" | grep -E "refs/tags/${AUDIT_TAG}$" | awk 'NR==1{print $1}')"
  fi
  echo "[remote-audit] tag=$AUDIT_TAG remote_deref=${tag_deref:-缺失} (expect remote_sha=$remote_sha)"
  if [ -z "$tag_deref" ]; then
    audited=NO
    fail "远端 tag $AUDIT_TAG 不存在——请从远端创建：git tag -a $AUDIT_TAG $remote_sha 并推送"
  elif [ "$tag_deref" != "$remote_sha" ]; then
    audited=NO
    fail "tag $AUDIT_TAG 远端 deref=$tag_deref != remote_sha=$remote_sha（tag 指向本地临时提交/旧提交）——请从远端重建：git tag -a $AUDIT_TAG $remote_sha（force）"
  else
    pass "tag $AUDIT_TAG 远端 deref == remote_sha（tag 可外部审计）"
  fi
fi

if [ "$audited" = "YES" ]; then
  echo "✓ 同源可审计通过（branch=$BRANCH remote_sha=$remote_sha mode=$audit_mode tree=$local_tree tag_deref=$tag_deref）"
else
  echo "✗ 同源可审计失败：部署提交未推送到 origin/$BRANCH 或 tag 未指向远端 sha，报告不可外部审计"
fi

# ---- 写信号（供 selfcheck 判定 consistent + audit 行）----
if [ "$NO_SIGNAL" != "1" ]; then
  # shellcheck source=lib/reports-path.sh
  source "$REPO/scripts/lib/reports-path.sh"
  REPORTS_HOST="$(resolve_reports_host)" || exit 1
  SIGNAL="${1:-$REPORTS_HOST/.internal/.remote_audit.signal}"
  mkdir -p "$(dirname "$SIGNAL")"
  RUN_ID="${SELFCHECK_RUN_ID:-$(date -u +%s)-$$}"
  TS="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  # M3.0.9 T1：增加 local_sha / audit_mode / tag / tag_deref 字段（detail 内不得含 '|'）
  printf 'sig=1|run_id=%s|ts=%s|audited=%s|local_sha=%s|local_tree=%s|remote_tree=%s|remote_sha=%s|audit_mode=%s|tag=%s|tag_deref=%s|detail=%s\n' \
    "$RUN_ID" "$TS" "$audited" "$local_commit" "$local_tree" "$remote_tree" "$remote_sha" \
    "$audit_mode" "$AUDIT_TAG" "$tag_deref" "$(printf '%s' "${detail:-ok}" | tr '|' '/')" > "$SIGNAL"
  echo "[remote-audit] 信号 audited=$audited mode=$audit_mode → $SIGNAL"
fi

exit "$rc"
