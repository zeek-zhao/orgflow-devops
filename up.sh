#!/usr/bin/env bash
# up.sh —— M0-v2 逐服务编排（去顶层 Compose，文档 R3 / C-3）
# 每个服务用 docker compose -f services/<svc>/compose.yml 单独起；网络/卷 external 幂等预建。
# 顺序/依赖取 services/manifest.tsv；零停机：存在即跳过，禁 --force/down/prune。
#
# 用法：
#   up.sh                       按 manifest 顺序起全栈
#   up.sh --only <svc>          单起（等价于旧的位置参数）
#   up.sh --from <svc>          从某服务起（前面已健康则跳过）
#   up.sh --no-pull             不拉镜像（默认会 pull）
#   up.sh --dry-run             只演不跑
#   up.sh --json                机读：每步一行 JSON
#   up.sh --recreate <svc>      配置指纹变更时安全重建单个服务（5s 确认+健康等待）
#   up.sh <svc>                 兼容旧写法 = --only <svc>
#   DRY_RUN=1 / FORCE_PULL=1 / JSON=1 / FP_STRICT=1 环境变量同样生效
# T3 配置指纹：compose+env+镜像 的 sha256 写入容器 label org.of.fp；
#   指纹 stale 时默认只提示（零停机），FP_STRICT=1 才自动 force-recreate；
#   --recreate <svc> 显式重建（文档验收链路，失败只打印回滚命令不自动回滚）。
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"
# 独立命名空间测试可覆盖：ENV_FILE 指向 v2 env，CONTAINER_PREFIX=ofv2 让 cid/健康探测匹配。
# 默认值保持线上不变（config/defaults.env / of-*），对现有部署零影响。
ENVFILE="${ENV_FILE:-config/defaults.env}"
# T10：本地构建镜像模式（config/images.env）默认关闭；仅 USE_LOCAL_IMAGES=1 时并入 DC。
# 默认路径仍只读 defaults.env，compose 回退已验证 GHCR digest → 零停机、不依赖本地是否构建过。
IMAGES_ENV="${IMAGES_ENV:-config/images.env}"
USE_LOCAL_IMAGES="${USE_LOCAL_IMAGES:-0}"
PREFIX="${CONTAINER_PREFIX:-of}"

# M1 T9.1：Jenkins SSH 密钥不在 .env（安全基线），重建/单起时自动从 secrets/ 注入，
# 避免 JCasC 拿到空私钥导致 agent 节点脱机。已有 env 值（显式 export）优先，不覆盖。
if [[ -z "${JENKINS_AGENT_SSH_KEY:-}" && -s secrets/agent_ssh_key ]]; then
  export JENKINS_AGENT_SSH_KEY="$(cat secrets/agent_ssh_key)"
fi
if [[ -z "${JENKINS_AGENT_HOST_KEY:-}" && -s secrets/agent_host_key.pub ]]; then
  export JENKINS_AGENT_HOST_KEY="$(awk '{print $1" "$2}' secrets/agent_host_key.pub)"
fi
# M2.3：ci-bot SSH 私钥（gerrit-trigger 收事件 + pipeline checkout/SSH review 回写 Verified）。
# 从 secrets/ 注入，不进仓库/.env；已有 env 值优先。公钥已注册 Gerrit，严禁覆盖私钥。
if [[ -z "${GERRIT_CI_SSH_KEY:-}" && -s secrets/gerrit_ci_ssh_key ]]; then
  export GERRIT_CI_SSH_KEY="$(cat secrets/gerrit_ci_ssh_key)"
fi
# M2.3：registry CI 凭据（buildctl push + REST 校验）。从 gitignore 的 .env 读取，
# 若宿主未显式 export 则补读，让 jenkins compose 的 ${REGISTRY_USER}/${REGISTRY_PASSWORD} 拿到值。
if [[ -f .env ]]; then
  [[ -n "${REGISTRY_USER:-}" ]] || export REGISTRY_USER="$(sed -n 's/^REGISTRY_USER=//p' .env | head -1)"
  [[ -n "${REGISTRY_PASSWORD:-}" ]] || export REGISTRY_PASSWORD="$(sed -n 's/^REGISTRY_PASSWORD=//p' .env | head -1)"
  # M2.3 收口 P2-4：CI 独立账号（第二 htpasswd 用户），同样从 .env 补读并 export，
  # 让 registry/jenkins compose 的 ${REGISTRY_CI_USER}/${REGISTRY_CI_PASSWORD} 拿到值。
  [[ -n "${REGISTRY_CI_USER:-}" ]] || export REGISTRY_CI_USER="$(sed -n 's/^REGISTRY_CI_USER=//p' .env | head -1)"
  [[ -n "${REGISTRY_CI_PASSWORD:-}" ]] || export REGISTRY_CI_PASSWORD="$(sed -n 's/^REGISTRY_CI_PASSWORD=//p' .env | head -1)"
  # M2.5 P2-3：评审流 HTTP Basic 凭据（必填，无弱默认）。从 .env 补读并 export，
  # 让 jenkins compose 的 ${GERRIT_HTTP_PASSWORD:?} 拿到显式值；缺失则 compose fail-fast。
  [[ -n "${GERRIT_HTTP_USER:-}" ]] || export GERRIT_HTTP_USER="$(sed -n 's/^GERRIT_HTTP_USER=//p' .env | head -1)"
  [[ -n "${GERRIT_HTTP_PASSWORD:-}" ]] || export GERRIT_HTTP_PASSWORD="$(sed -n 's/^GERRIT_HTTP_PASSWORD=//p' .env | head -1)"
fi

# ---- 读 manifest（顺序 + 依赖）----
# r5 §4-5：health_url 等列为文档元数据，脚本不消费（原先解析进 HEALTHURL 却从未使用，已删）。
declare -a ORDER=()
declare -A DEPS=()
while IFS=$'\t' read -r order svc deps health monitor ping path tags kind; do
  [[ "$svc" == "service" || -z "$svc" ]] && continue
  ORDER+=("$svc"); DEPS["$svc"]="$deps"
done < <(python3.11 -c "import csv; [print('\t'.join([r['order'],r['service'],r['depends_on'],r['health_url_doc'],r['monitor_url_doc'],r['ping_url_doc'],r['public_path'],r['tags'],r['ui_kind']])) for r in csv.DictReader(open('services/manifest.tsv',encoding='utf-8-sig'),delimiter='\t') if r['service']]")

# project 名：默认 per-service（独立命名空间测试隔离）；
# 接管存量整栈容器（如线上 orgflow-minimal project）时设 COMPOSE_PROJECT=orgflow-minimal，
# 否则 --recreate 因 container_name 归属不同 project 而静默失败（T8 上线窗口实测发现）。
svc_project() { echo "${COMPOSE_PROJECT:-orgflow-$1}"; }
svc_compose() { echo "services/$1/compose.yml"; }
# T10：USE_LOCAL_IMAGES=1 时把 images.env 放最后（后者覆盖前者）注入本地镜像名。
DC() {
  local extra=() svc="$1"
  shift  # 去掉服务名，剩余参数（up/pull/config 及选项）原样透传给 docker compose
  [[ "$USE_LOCAL_IMAGES" == "1" ]] && extra=(--env-file "$IMAGES_ENV")
  # M2.0 P1：原实现丢弃 "$@"（只拼 -p/-f 不接子命令），导致 DC up/pull 打印 usage 却退出 0
  # ——这是"重建了但没重建"假成功的真正根因。修复：透传剩余参数。
  docker compose --env-file "$ENVFILE" "${extra[@]}" -p "$(svc_project "$svc")" -f "$(svc_compose "$svc")" "$@"
}

# T10：解析默认（GHCR）镜像名，用于 dry-run 展示回退目标
DC_GHCR() { docker compose --env-file "$ENVFILE" -p "$(svc_project "$1")" -f "$(svc_compose "$1")" config 2>/dev/null | awk '/^[[:space:]]+image:/{gsub(/^[[:space:]]+image:[[:space:]]*/,""); print; exit}'; }

# T10：本地镜像模式前置校验——lock 有 PENDING-BUILD 或镜像缺失 ⇒ 告警并回退默认 GHCR。
# 绝不静默指向不存在的 tag 导致容器起不来。返回 0=可安全用本地镜像，1=必须回退。
local_images_ready() {
  local target="${1:-}"
  [[ "$USE_LOCAL_IMAGES" == "1" ]] || return 1
  # lock 门禁：tag 一致性 + PENDING-BUILD 判定（T10/T11 共用 check-images.sh lock）
  if ! bash scripts/check-images.sh --mode=lock >/dev/null 2>&1; then
    echo "  [warn] check-images.sh lock 未通过（PENDING-BUILD/tag 不一致）→ 回退默认 GHCR 镜像" >&2
    return 1
  fi
  # 目标服务的 lock imageId 必须非 PENDING、且本地镜像真实存在
  local img iid
  img="$(grep -E "^IMAGE_$(echo "$target"|tr 'a-z-' 'A-Z_')=" "$IMAGES_ENV" 2>/dev/null | head -1 | cut -d= -f2-)"
  iid="$(awk -F'\t' -v s="$target" '$1==s{print $3}' tests/images.lock 2>/dev/null)"
  [[ -n "$img" && "$iid" != "PENDING-BUILD" && -n "$iid" ]] || {
    echo "  [warn] $target 的 lock imageId=PENDING-BUILD 或缺失 → 回退默认 GHCR 镜像" >&2
    return 1
  }
  if ! docker image inspect "$img" >/dev/null 2>&1; then
    echo "  [warn] 本地镜像 $img 不存在 → 回退默认 GHCR 镜像" >&2
    return 1
  fi
  return 0
}

# ---- 资源真源（defaults.env 注入，带 orgflow-minimal_ 前缀 = §2.5 第0步真实名）----
NET="$(grep -E '^ORG_NETWORK=' "$ENVFILE" | cut -d= -f2-)"
V_CA="$(grep -E '^CA_DATA_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
V_LDAPD="$(grep -E '^LDAP_DATA_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
V_LDAPC="$(grep -E '^LDAP_CONFIG_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
# M1：Jenkins home 卷（若 env 未定义则留空，下面循环跳过空值，向后兼容 M0）
V_JENKINS="$(grep -E '^JENKINS_HOME_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
# M2.2：registry 镜像数据卷与鉴权卷
V_REG_DATA="$(grep -E '^REGISTRY_DATA_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
V_REG_AUTH="$(grep -E '^REGISTRY_AUTH_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
# M2.3：BuildKit 构建缓存卷
V_BUILDER="$(grep -E '^BUILDER_CACHE_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
# M2.4：自检报告共享卷（Jenkins 写 / Caddy 只读）
V_SELFCHECK="$(grep -E '^SELFCHECK_REPORTS_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
# M3.0.1 T6：Gerrit index named volume（替代匿名卷，去手工 reindex）
V_GERRIT_INDEX="$(grep -E '^GERRIT_INDEX_VOLUME=' "$ENVFILE" | cut -d= -f2-)"
SUBNET="$(grep -E '^NET_SUBNET=' "$ENVFILE" | cut -d= -f2-)"

# ---- 参数 ----
MODE="full"; FROM=""; TARGET=""
DRY=0; FORCE=0; PULL=1; RECREATE=0
JSON="${JSON:-0}"
FP_STRICT="${FP_STRICT:-0}"
[[ "${DRY_RUN:-0}" == "1" ]] && DRY=1
[[ "${FORCE_PULL:-0}" == "1" ]] && FORCE=1
while (( $# )); do
  case "$1" in
    --json) JSON=1; shift ;;
    --from) FROM="${2:-}"; MODE="from"; shift 2 ;;
    --only) TARGET="${2:-}"; MODE="single"; shift 2 ;;
    --recreate) TARGET="${2:-}"; MODE="single"; RECREATE=1; FORCE=1; shift 2 ;;
    --no-pull) PULL=0; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    -*) echo "未知参数: $1" >&2; exit 2 ;;
    *) TARGET="$1"; MODE="single"; shift ;;
  esac
done
start_ts=$(date +%s)

# ---- 前置渲染（M2.1 复核项）：确保 bind mount 依赖的生成物在起栈前是文件 ----
# Gerrit compose 挂载 ../../out/urls.env → /etc/orgflow/urls.env:ro。若该文件缺失，
# docker 会把挂载源建成目录，entrypoint 的 `[[ -f ]]` 判定失效 → canonicalWebUrl 空、
# 容器 FATAL。渲染幂等、只读 env、纯文本生成；精简 env 缺端口时回退 defaults.env。
# 所有提示走 stderr，避免污染 --json 机读输出。
ensure_render_artifacts() {
  local u="out/urls.env"
  if [[ -e "$u" && ! -f "$u" ]]; then
    echo "→ $u 是目录（曾被 docker 误建），移除后重建" >&2
    rmdir "$u" 2>/dev/null || { echo "✗ 无法移除 $u 目录" >&2; return 1; }
  fi
  if [[ ! -f "$u" ]]; then
    echo "→ 起栈前前置渲染 $u（ENV_FILE=$ENVFILE）" >&2
    ENV_FILE="$ENVFILE" bash scripts/render-urls.sh >&2 || return 1
  fi
}
ensure_render_artifacts || { echo "✗ 前置渲染失败，中止起栈" >&2; exit 2; }

# M1 T9.1：实起 jenkins（非 dry-run）时缺密钥直接拦，避免 JCasC 空私钥让节点脱机。
if (( ! DRY )) && [[ "$TARGET" == "jenkins" && ( -z "${JENKINS_AGENT_SSH_KEY:-}" || -z "${JENKINS_AGENT_HOST_KEY:-}" ) ]]; then
  echo "✗ 起 jenkins 缺 SSH 密钥：先跑 scripts/gen-jenkins-secrets.sh 生成 secrets/（见 docs/services/jenkins.md）" >&2
  exit 2
fi

# M3.0.8 T2（G2）：起栈前置底盘检查——Docker Root Dir / 磁盘水位 / Tailscale。
# 2026-12-01 故障中 dockerd 落回 9.8G 小分区，up.sh 只在 dnsmasq 报 "no space"，看不出根因。
# 这里先在宿主跑同一套 check-host-storage.sh（只断言不写信号），失败即明确输出指引并中止。
if (( ! DRY )) && [[ "$MODE" == "full" ]] && [ -f "$ROOT/scripts/check-host-storage.sh" ]; then
  (( JSON )) || echo "[up] 起栈前置：宿主底盘检查（Docker Root Dir / 磁盘 / Tailscale）"
  if ! CHECK_NO_SIGNAL=1 bash "$ROOT/scripts/check-host-storage.sh" >/dev/null 2>&1; then
    echo "✗ data-root 落回 /var/lib/docker（小分区）或磁盘/Tailscale 底盘异常，拒绝起栈" >&2
    echo "  按 docs/records/执行日志/2026-12-01.md 的哨兵路径重启 dockerd：" >&2
    echo "    rm -f /var/run/cloudstudio/dockerd/.dockerd  # → supervisord 拉起并加载 daemon.json（data-root=/ags/workbuddy-data/docker-main）" >&2
    echo "  或手动：CHECK_NO_SIGNAL=1 bash scripts/check-host-storage.sh 查看三条断言详情" >&2
    exit 2
  fi
  (( JSON )) || echo "[up] 起栈前置：宿主底盘检查通过"
fi

# M3.0.10 T2（H3/H4）：部署 tag 归一——以远端 tag 为唯一真源，消除本地误指的脏 tag。
# 发布顺序固定：commit → push origin <branch> → fetch --tags --force → 在远端 sha 打 tag → push tag → up.sh。
# 本函数只做归一（本地 deref != 远端 deref 时以远端为准重建本地 tag），并打印调整前后值；不推 tag。
normalize_deploy_tag() {
  local tag="${DEPLOY_TAG:-m3.0-closure}" branch remote_deref local_deref rc=0
  branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || echo '')"
  if [[ -z "$branch" ]]; then
    (( JSON )) || echo "[up] tag 归一：detached HEAD，跳过（设 DEPLOY_TAG 并 checkout 分支生效）"
    return 0
  fi
  git -C "$ROOT" fetch --tags --force origin "$branch" >/dev/null 2>&1 \
    || { (( JSON )) || echo "[up] tag 归一：git fetch --tags --force 失败，跳过"; return 0; }
  # annotated tag 取 ^{} 解引用行；轻量 tag 回退普通行。
  remote_deref="$(timeout 25 git -C "$ROOT" ls-remote --tags origin "refs/tags/${tag}^{}" 2>/dev/null | awk 'NR==1{print $1}')"
  [[ -n "$remote_deref" ]] || remote_deref="$(timeout 25 git -C "$ROOT" ls-remote --tags origin "refs/tags/${tag}" 2>/dev/null | awk 'NR==1{print $1}')"
  if [[ -z "$remote_deref" ]]; then
    (( JSON )) || echo "[up] tag 归一：远端无 tag $tag，跳过（未打 tag 的分支不算异常）"
    return 0
  fi
  # 确保远端 tag 指向的 commit 对象本地可达（fetch 已覆盖，兜底再取一次）。
  git -C "$ROOT" cat-file -e "${remote_deref}^{commit}" 2>/dev/null \
    || git -C "$ROOT" fetch --quiet origin "$branch" >/dev/null 2>&1 || true
  local_deref="$(git -C "$ROOT" rev-parse "${tag}^{}" 2>/dev/null || echo '')"
  if [[ "$local_deref" != "$remote_deref" ]]; then
    (( JSON )) || echo "[up] tag 归一：$tag 本地=${local_deref:-缺失} → 远端=$remote_deref（以远端为准）"
    git -C "$ROOT" tag -f -a "$tag" "$remote_deref" -m "m3.0.10 normalize to remote $remote_deref" >/dev/null 2>&1 || rc=1
    if (( rc == 0 )); then
      (( JSON )) || echo "[up] tag 归一：$tag 已重建指向远端 $remote_deref"
    else
      echo "✗ [up] tag 归一失败：无法重建本地 tag $tag" >&2
      return 1
    fi
  else
    (( JSON )) || echo "[up] tag 归一：$tag 本地/远端一致（$remote_deref）"
  fi
  return 0
}
if (( ! DRY )) && [[ "$MODE" == "full" ]]; then
  normalize_deploy_tag || { echo "✗ 部署 tag 归一失败，拒绝起栈" >&2; exit 2; }
fi

# M3.0.8 T3（G3）：起栈前置同源可审计检查——本地 HEAD 内容必须与远端分支一致。
if (( ! DRY )) && [[ "$MODE" == "full" ]] && [ -f "$ROOT/scripts/check-remote-audit.sh" ]; then
  (( JSON )) || echo "[up] 起栈前置：同源可审计检查（本地 HEAD tree vs origin/<branch>）"
  if ! CHECK_NO_SIGNAL=1 bash "$ROOT/scripts/check-remote-audit.sh" >/dev/null 2>&1; then
    echo "✗ 部署提交未推送到 origin/<branch>，报告不可外部审计，拒绝起栈" >&2
    echo "  请先 push 当前提交到 origin（git push / REST API 重建），再 make up" >&2
    echo "  或手动：CHECK_NO_SIGNAL=1 bash scripts/check-remote-audit.sh 查看详情" >&2
    exit 2
  fi
  (( JSON )) || echo "[up] 起栈前置：同源可审计检查通过"
fi

# ---- M3.0.9 T5（H5）：判据从"多久没备份"改为"这次起来验过没有" ----
# 服务只在测试期间运行、随时可能关机，不追求备份频率，只要求"起来时是好的"：
#   full 起栈前无条件补跑一次 backup-run.sh（备份+校验+原子写 status），verify.ok 才继续起栈；
#   成功写 .startup-anchor（本次启动 epoch）供 verify-backup 断言 finished_at 不早于本次启动。
#   不再有 26h/20h 时间判断（删掉"跳过补跑"分支）。--dry-run/--only/--from 不触发。
startup_backup_verify() {
  local backup_root="${BACKUP_ROOT:-/data/backups}" rc=0
  [[ -f "$ROOT/scripts/backup-run.sh" ]] || { echo "✗ 缺 scripts/backup-run.sh，无法在启动前验证备份" >&2; return 2; }
  (( JSON )) || echo "[up] 启动前置：无条件补跑备份（backup-run.sh，非定时器）"
  bash "$ROOT/scripts/backup-run.sh" "$backup_root" || rc=$?
  if (( rc != 0 )); then
    echo "✗ [up] 启动前备份补跑失败 rc=$rc（status.json 已写失败态），拒绝带病起栈" >&2
    return 2
  fi
  # verify.ok 真校验：status.json 必须存在且 verify.ok=true、exit_code=0
  if ! python3 - "$backup_root/status.json" <<'PY'
import json,sys
try:
    d=json.load(open(sys.argv[1],encoding='utf-8'))
    ok = d.get('verify',{}).get('ok') is True and d.get('exit_code')==0
except Exception:
    ok=False
sys.exit(0 if ok else 1)
PY
  then
    echo "✗ [up] 启动前备份 status.json verify.ok!=true 或 exit_code!=0，拒绝起栈" >&2
    return 2
  fi
  # 本次启动锚点：up.sh 的 start_ts（本轮启动时刻），verify-backup 比对 finished_at >= 此值
  printf '%s\n' "$start_ts" > "$backup_root/.startup-anchor"
  (( JSON )) || echo "[up] 启动前置：备份补跑完成（verify.ok=true），写入启动锚点 epoch=$start_ts"
  return 0
}
if (( ! DRY )) && [[ "$MODE" == "full" ]]; then
  if ! startup_backup_verify; then
    echo "✗ [up] 启动前备份验证未通过，中止起栈" >&2
    exit 2
  fi
fi

emit() {
  local svc="$1" phase="$2" img="$3" ms="$4" cid="$5" healthy="$6" note="${7:-}"
  if (( JSON )); then
    python3.11 - "$svc" "$phase" "$img" "$ms" "$cid" "$healthy" "$note" <<'PY'
import json,sys
s,ph,img,ms,cid,h,note=sys.argv[1:8]
print(json.dumps({"service":s,"phase":ph,"image":img,"ms":int(ms or 0),"container":cid,"healthy":h,"note":note},ensure_ascii=False))
PY
  else
    printf '  [%s] %s | 镜像=%s | 容器=%s | 健康=%s | %sms %s\n' \
      "$svc" "$phase" "${img:-—}" "${cid:0:12}" "$healthy" "$ms" "$note"
  fi
}
log_line() {
  local f="docs/records/执行日志/$(date +%F).md"; mkdir -p "$(dirname "$f")"
  printf '\n- up.sh %s（%s）→ %s；模式=%s JSON=%s DRY=%s\n' "$(date '+%H:%M:%S')" "${TARGET:-${FROM:-full}}" "$1" "$MODE" "$JSON" "$DRY" >> "$f"
}
img_of() { grep -E "^IMAGE_$(echo "$1"|tr 'a-z-' 'A-Z_')=" config/images.env 2>/dev/null | head -1 | cut -d= -f2-; }

# ---- T3 配置指纹：compose + env + 镜像ID 的 sha256 ----
fingerprint() {
  local svc="$1" img iid
  img="$(img_of "$svc")"
  # 镜像 ID：优先本地已存在镜像；不存在则用镜像名占位（指纹仍随 env/compose 变化）
  iid="$(docker image inspect "${img:-none}" --format '{{.Id}}' 2>/dev/null || echo "${img:-none}")"
  # T10：images.env 纳入指纹输入——切本地/GHCR 模式后指纹变化可见（USE_LOCAL_IMAGES 影响实际镜像）
  { cat "services/$svc/compose.yml" "$ENVFILE" "$IMAGES_ENV" 2>/dev/null
    echo "IMAGE=$img"; echo "IID=$iid"; echo "USE_LOCAL_IMAGES=$USE_LOCAL_IMAGES"; } 2>/dev/null | sha256sum | awk '{print $1}'
}
container_fp() {
  local cid; cid="$(svc_cid "$1")"
  [[ -n "$cid" ]] || { echo ""; return; }
  docker inspect -f '{{index .Config.Labels "org.of.fp"}}' "$cid" 2>/dev/null | grep -v '^<no value>$' || true
}
fp_status() {
  local svc="$1" want have cid
  cid="$(svc_cid "$svc")"
  [[ -n "$cid" ]] || { echo "absent"; return; }
  want="$(fingerprint "$svc")"; have="$(container_fp "$svc")"
  [[ -z "$have" ]] && { echo "baseline"; return; }   # 无 label：线上存量容器，不自动重建
  [[ "$have" == "$want" ]] && echo "match" || echo "stale"
}

# ---- 幂等预建网络/卷（存在即跳过，禁 --force / 禁先 rm）----
res_note() { (( JSON )) || echo "[res] $1"; }
ensure_resources() {
  if docker network inspect "$NET" >/dev/null 2>&1; then
    res_note "网络 $NET 已存在，跳过"
  else
    (( DRY )) && { res_note "[dry] 将建网络 $NET $SUBNET"; return 0; }
    docker network create --driver bridge --subnet "$SUBNET" "$NET" >/dev/null
    res_note "✓ 建网络 $NET $SUBNET"
  fi
  for v in "$V_CA" "$V_LDAPD" "$V_LDAPC" "$V_JENKINS" "$V_REG_DATA" "$V_REG_AUTH" "$V_BUILDER" "$V_SELFCHECK" "$V_GERRIT_INDEX"; do
    [[ -z "$v" ]] && continue
    if docker volume inspect "$v" >/dev/null 2>&1; then
      res_note "卷 $v 已存在，跳过"
    else
      (( DRY )) && { res_note "[dry] 将建卷 $v"; continue; }
      docker volume create "$v" >/dev/null
      res_note "✓ 建卷 $v"
    fi
  done
  # M2.4 Phase3：自检报告卷由 Jenkins（uid 1000）写、Caddy 只读挂；docker volume create 默认 root:root 755，
  # jenkins 进程无权写 → Pipeline writeFile 抛 AccessDeniedException。用 Jenkins 镜像以 root 一次性 chown，幂等。
  if [[ -n "$V_SELFCHECK" ]] && docker volume inspect "$V_SELFCHECK" >/dev/null 2>&1 && (( ! DRY )); then
    local jimg; jimg="$(grep -E '^IMAGE_JENKINS=' "$ENVFILE" | cut -d= -f2-)"
    if [[ -n "$jimg" ]]; then
      docker run --rm --user root --entrypoint chown -v "$V_SELFCHECK:/_sc" "$jimg" -R 1000:1000 /_sc >/dev/null 2>&1 \
        && res_note "✓ 报告卷属主修正为 1000:1000" \
        || { (( JSON )) || echo "[res] 警告：报告卷属主修正失败（需人工 chown $V_SELFCHECK 为 1000:1000）" >&2; }
    fi
  fi
}

svc_cid() { docker ps -aq -f "name=^${PREFIX}-$1\$" 2>/dev/null | head -1; }
svc_healthy() {
  local cid; cid="$(svc_cid "$1")"; [[ -z "$cid" ]] && return 1
  local st; st="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}running{{end}}' "$cid" 2>/dev/null)"
  [[ "$st" == "healthy" || "$st" == "running" || "$st" == "exited" ]]
}
dep_ready() {
  local svc="$1" dep
  for dep in ${DEPS[$svc]//,/ }; do
    [[ -z "$dep" ]] && continue
    if [[ "$dep" == certs-init ]]; then
      local cid; cid="$(svc_cid certs-init)"
      [[ -n "$cid" && "$(docker inspect -f '{{.State.ExitCode}}' "$cid" 2>/dev/null)" == "0" ]] || return 1
    else
      svc_healthy "$dep" || return 1
    fi
  done
}
wait_healthy() {
  local svc="$1" i
  for i in $(seq 1 45); do svc_healthy "$svc" && return 0; sleep 2; done
  return 1
}

run_one() {
  local svc="$1" t0 t1 cid healthy="—" img note="" fp
  if ! dep_ready "$svc"; then note="(依赖未就绪，跳过依赖仅起本体)"; fi
  # dry-run 优先：无论是否已健康，都只演不跑（§8.3 要 dry-run 输出 manifest 顺序）
  if (( DRY )); then
    # T10：解析实际会选用的镜像（本地模式就绪→本地名，否则 GHCR 回退），便于验收
    local dry_img
    if [[ "$USE_LOCAL_IMAGES" == "1" ]] && local_images_ready "$svc"; then
      dry_img="$(img_of "$svc")"
    else
      dry_img="$(DC_GHCR "$svc")"
    fi
    emit "$svc" "dry" "$dry_img" 0 "" "—" "只演不跑 $note"; return 0
  fi
  if svc_healthy "$svc" && (( ! FORCE )); then
    # T3：指纹 stale 时默认只提示（零停机）；FP_STRICT=1 才自动重建
    local fps; fps="$(fp_status "$svc")"
    if [[ "$fps" == "stale" ]]; then
      note="$note (配置指纹 stale)"
      if [[ "$FP_STRICT" == "1" ]]; then
        note="$note → FP_STRICT 自动重建"
        FORCE=1
      fi
    fi
    if (( ! FORCE )); then
      cid="$(svc_cid "$svc")"; emit "$svc" "skip" "$(img_of "$svc")" 0 "$cid" "healthy" "skip (already healthy) $note"; return 0
    fi
  fi
  # T10：本地镜像模式前置校验——依赖未就绪则本次降级为默认 GHCR（避免起不来）。
  # 用局部覆盖 USE_LOCAL_IMAGES，仅作用于本服务本次启动，不改全局/其它服务。
  local saved_local="$USE_LOCAL_IMAGES"
  if [[ "$USE_LOCAL_IMAGES" == "1" ]] && ! local_images_ready "$svc"; then
    USE_LOCAL_IMAGES=0
  fi
  fp="$(fingerprint "$svc")"
  # M2.0 P1：重建前记录 StartedAt，FORCE 分支据此判断是否真的重建（防"重建了但没重建"假成功）
  local old_started=""
  (( FORCE )) && old_started="$(docker inspect -f '{{.State.StartedAt}}' "$(svc_cid "$svc")" 2>/dev/null || true)"
  t0=$(date +%s%3N)
  # M2.0 P1：捕获 pull 输出与退出码，失败打印 stderr 末 15 行并中止（原 >/dev/null 吞错误导致假成功）
  if (( PULL )) && [[ "$USE_LOCAL_IMAGES" != "1" ]]; then
    local pull_out pull_rc=0
    pull_out="$(DC "$svc" pull 2>&1)" || pull_rc=$?
    if (( pull_rc != 0 )); then
      echo "✗ [$svc] pull 失败（exit $pull_rc），stderr 末 15 行：" >&2
      printf '%s\n' "$pull_out" | tail -15 >&2
      USE_LOCAL_IMAGES="$saved_local"
      return 1
    fi
  fi
  # --recreate/FP_STRICT 重建才加 --force-recreate；普通 up 对不健康容器只 up -d（不改线上健康容器）
  # M2.0 P1：显式 --pull never（拉取已由上方独立步骤完成），避免坏镜像在 up 阶段隐式拉取阻塞；
  #         捕获 compose up 输出与退出码，失败打印 stderr 末 15 行并 return 1
  local up_out up_rc=0
  if (( FORCE )); then
    up_out="$(FP_VALUE="$fp" DC "$svc" up -d --no-deps --pull never --force-recreate "$svc" 2>&1)" || up_rc=$?
  else
    up_out="$(FP_VALUE="$fp" DC "$svc" up -d --no-deps --pull never "$svc" 2>&1)" || up_rc=$?
  fi
  if (( up_rc != 0 )); then
    echo "✗ [$svc] compose up 失败（exit $up_rc），stderr 末 15 行：" >&2
    printf '%s\n' "$up_out" | tail -15 >&2
    USE_LOCAL_IMAGES="$saved_local"
    return 1
  fi
  t1=$(date +%s%3N)
  # 等容器名出现（compose 创建有微小延迟；一次性容器可能已 Exited，用 -aq 查）
  for _ in 1 2 3 4 5; do cid="$(svc_cid "$svc")"; [[ -n "$cid" ]] && break; sleep 1; done
  # M2.0 P1：FORCE 分支比对 StartedAt——compose 报成功但容器未重建（StartedAt 未变）判失败
  if (( FORCE )) && [[ -n "$old_started" ]]; then
    local new_started=""
    new_started="$(docker inspect -f '{{.State.StartedAt}}' "$cid" 2>/dev/null || true)"
    if [[ -n "$new_started" && "$new_started" == "$old_started" ]]; then
      echo "✗ [$svc] force-recreate 后 StartedAt 未变（$old_started）——判定重建失败" >&2
      USE_LOCAL_IMAGES="$saved_local"
      return 1
    fi
  fi
  if wait_healthy "$svc"; then healthy="healthy"; else healthy="UNHEALTHY"; fi
  [[ -n "$cid" ]] || cid="$(svc_cid "$svc")"
  USE_LOCAL_IMAGES="$saved_local"  # T10：恢复全局开关，降级只作用于本服务本次启动
  emit "$svc" "up" "$(img_of "$svc")" "$((t1-t0))" "$cid" "$healthy" "$note"
  [[ "$healthy" == "healthy" ]]
}

SEQ=()
if [[ "$MODE" == "single" ]]; then
  [[ " ${ORDER[*]} " == *" $TARGET "* ]] || { echo "未知服务: $TARGET" >&2; exit 2; }
  SEQ=("$TARGET")
elif [[ "$MODE" == "from" ]]; then
  [[ " ${ORDER[*]} " == *" $FROM "* ]] || { echo "未知服务: $FROM" >&2; exit 2; }
  seen=0
  for s in "${ORDER[@]}"; do
    [[ "$s" == "$FROM" ]] && seen=1
    if (( seen )) || ! svc_healthy "$s"; then SEQ+=("$s"); fi
  done
else
  SEQ=("${ORDER[@]}")
fi

# --recreate：打印回滚命令 + 5 秒确认窗口（非交互用 sleep，Ctrl-C 可取消）
if (( RECREATE )); then
  old_cid="$(svc_cid "$TARGET")"
  old_img="$(docker inspect -f '{{.Image}}' "$old_cid" 2>/dev/null || echo '(无)')"
  old_id="${old_img#sha256:}"
  echo "⚠ 即将重建 $TARGET（单服务，不影响其它容器）" >&2
  echo "  回滚命令：docker run -d --name ${PREFIX}-${TARGET} ... （旧镜像 ${old_id:0:19}）；或 git revert 后 bash up.sh --recreate $TARGET" >&2
  echo "  5 秒内可 Ctrl-C 取消…" >&2
  sleep 5
fi

(( ! JSON )) && echo "== up.sh 逐服务顺序启动（顺序: ${SEQ[*]}）=="
ensure_resources

# M2.5 P0 / m2.5.1 P2-1：构建相关容器「启动前预检 + 启动后取证」两段式（宿主 docker 权限）。
# 启动前：只采集宿主三项并校验 docker 未被限权（判据 1/2），落 host-preflight.json；
#         宿主已被限权立即 BLOCKED 退出，绝不带病启动构建容器。
# 启动后：完整采集四项并与前置快照比对，落 latest-of-builder.json（门禁消费）+ latest.json（副本）。
# 只记录实际值、不满足即 BLOCKED 非 0 退出，绝不写 full-quota PASS。
QUOTA_OUT="$ROOT/artifacts/quota"

quota_preflight() {
  local svc="$1" qrc=0
  (( DRY )) && { (( JSON )) || echo "[quota] [dry] 跳过 $svc 宿主预检"; return 0; }
  mkdir -p "$QUOTA_OUT"
  (( JSON )) || echo "[quota] 启动前宿主预检 $svc（${PREFIX}-${svc}）：nproc/MemTotal/docker info…"
  bash "$ROOT/scripts/quota-guard.sh" --container "${PREFIX}-${svc}" --out "$QUOTA_OUT" --preflight
  qrc=$?
  if (( qrc != 0 )); then
    echo "✗ [$svc] 启动前宿主资源预检 BLOCKED（quota-guard --preflight exit $qrc），docker 疑似被限权，停止启动" >&2
    return 1
  fi
  return 0
}

quota_record() {
  local svc="$1" qrc=0
  (( DRY )) && { (( JSON )) || echo "[quota] [dry] 跳过 $svc 证据采集"; return 0; }
  mkdir -p "$QUOTA_OUT"
  (( JSON )) || echo "[quota] 启动后采集 $svc（${PREFIX}-${svc}）四项资源并与预检比对…"
  bash "$ROOT/scripts/quota-guard.sh" --container "${PREFIX}-${svc}" --out "$QUOTA_OUT" --compare-preflight "$QUOTA_OUT/host-preflight.json"
  qrc=$?
  if (( qrc != 0 )); then
    echo "✗ [$svc] 构建资源铁律 BLOCKED（quota-guard exit $qrc），停止启动后续服务" >&2
    return 1
  fi
  return 0
}

failed=0; failed_at=""
for s in "${SEQ[@]}"; do
  # 启动前先做宿主预检（仅 builder / jenkins-agent），docker 被限权立即中止，不带病启动
  case "$s" in
    builder|jenkins-agent)
      if ! quota_preflight "$s"; then failed=1; failed_at="$s"; break; fi
      ;;
  esac
  if ! run_one "$s"; then failed=1; failed_at="$s"; break; fi
  # 启动后取证并与预检比对，落 latest-of-builder.json（门禁消费）
  case "$s" in
    builder|jenkins-agent)
      if ! quota_record "$s"; then failed=1; failed_at="$s"; break; fi
      ;;
  esac
done

if (( failed )); then
  idx=-1; for i in "${!SEQ[@]}"; do [[ "${SEQ[$i]}" == "$failed_at" ]] && idx=$i; done
  remain=$(( ${#SEQ[@]} - idx - 1 ))
  if (( JSON )); then python3.11 -c "import json;print(json.dumps({'failed':True,'at':'$failed_at','remaining':$remain}))"; else echo "✗ 失败于 $failed_at；后续 $remain 步未执行" >&2; fi
  (( RECREATE )) && echo "  回滚：用旧 imageId 重建 $failed_at；或 git revert 后重试（不自动回滚）" >&2
  log_line "失败于 $failed_at；后续 $remain 步未执行"; exit 1
fi
msg="全部 ${#SEQ[@]} 步 healthy"
(( JSON )) || echo "✓ $msg"
log_line "$msg"
exit 0
