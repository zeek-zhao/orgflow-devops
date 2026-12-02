// 功能级探测（M2.4 Phase3）：verify-feature.sh status-page，在 orgflow-agent 执行。
// M3.0.1 T4：追加"报告与代码同源"断言；M3.0.2 T6：改真校验（commit/deployTag/tagCommit/consistent）。
// 凭据经 Jenkins withCredentials 注入 env，不进命令行/console。
pipeline {
    agent { label 'orgflow-agent' }
    options { timestamps(); timeout(time: 5, unit: 'MINUTES') }
    stages {
        stage('feature') {
            steps {
                withCredentials([
                  string(credentialsId: 'ldap-admin-password', variable: 'LDAP_BIND_PASSWORD'),
                  usernamePassword(credentialsId: 'registry-ci', usernameVariable: 'REGISTRY_CI_USER', passwordVariable: 'REGISTRY_CI_PASSWORD')
                ]) {
                    sh """
                        /opt/orgflow/shared/bin/verify-feature.sh status-page
                    """
                }
            }
        }
        stage('report-consistency') {
            steps {
                // M3.0.2 T6：只读 latest.json，commit/deployTag/tagCommit + consistent 字段齐全。
                // m3.0.10 T1/T3（H1/H2）：tagCommit 是远端真源（audit_tag_deref），commit 是本机工作区头，
                //   两者允许不同（tree-equal）；本断言改判 tagCommit == audit_tag_deref（均非 unknown），
                //   杜绝"commit==tagCommit"本地同源自证。consistent 由 selfcheck 三条件算，这里只验字段一致。
                // 反证：伪造 tagCommit=deadbee 而 audit_tag_deref 为真实 SHA → FAILURE（见 console 注释）。
                sh '''
                    set -uo pipefail
                    R=/opt/orgflow/reports/latest.json
                    rc=0
                    if [ ! -f "$R" ]; then echo "✗ 缺 $R"; rc=1; else
                      commit="$(jq -r '.commit // empty' "$R" 2>/dev/null)"
                      dtag="$(jq -r '.deployTag // empty' "$R" 2>/dev/null)"
                      tcommit="$(jq -r '.tagCommit // empty' "$R" 2>/dev/null)"
                      atderef="$(jq -r '.audit_tag_deref // empty' "$R" 2>/dev/null)"
                      cons="$(jq -r '.consistent // empty' "$R" 2>/dev/null)"
                      echo "[同源] commit=$commit deployTag=$dtag tagCommit=$tcommit audit_tag_deref=$atderef consistent=$cons"
                      [ -n "$commit" ] || { echo "✗ commit 空"; rc=1; }
                      [ -n "$dtag" ] || { echo "✗ deployTag 字段缺失（旧报告）"; rc=1; }
                      [ "$dtag" != "none" ] || { echo "✗ deployTag=none（HEAD 无匹配 tag）"; rc=1; }
                      [ -n "$tcommit" ] || { echo "✗ tagCommit 字段缺失（旧报告）"; rc=1; }
                      [ "$tcommit" != "unknown" ] || { echo "✗ tagCommit=unknown"; rc=1; }
                      [ -n "$atderef" ] || { echo "✗ audit_tag_deref 字段缺失（旧报告）"; rc=1; }
                      [ "$atderef" != "unknown" ] || { echo "✗ audit_tag_deref=unknown"; rc=1; }
                      [ "$cons" = "YES" ] || { echo "✗ consistent=$cons != YES"; rc=1; }
                      # m3.0.10 T3：tagCommit 必须等于远端 tag deref（单一权威 SHA）。
                      [ "$tcommit" = "$atderef" ] || { echo "✗ tagCommit=$tcommit != audit_tag_deref=$atderef（远端真源）"; rc=1; }
                    fi
                    exit "$rc"
                '''
            }
        }
        stage('report-freshness') {
            steps {
                // m3.0.5 T2（D1）：报告时效断言——latest.json 必须有 generated_at 且为合法 ISO8601；
                // HTML 必须内嵌同一时间串（供前端计算 age）。反证：删 generated_at → FAILURE。
                sh '''
                    set -uo pipefail
                    R=/opt/orgflow/reports/latest.json
                    H=/opt/orgflow/reports/latest.html
                    rc=0
                    [ -f "$R" ] || { echo "✗ 缺 $R"; exit 1; }
                    [ -f "$H" ] || { echo "✗ 缺 $H"; exit 1; }
                    gen="$(jq -r '.generated_at // empty' "$R" 2>/dev/null)"
                    genr="$(jq -r '.generator // empty' "$R" 2>/dev/null)"
                    echo "[时效] generated_at=$gen generator=$genr"
                    [ -n "$gen" ] || { echo "✗ generated_at 缺失（旧版本报告，请重跑 selfcheck）"; rc=1; }
                    [ -n "$genr" ] || { echo "✗ generator 缺失"; rc=1; }
                    # 可解析校验：agent 容器无 python3，用 GNU date -d 解析 ISO8601（Z→+00:00）。
                    if [ -n "$gen" ]; then
                      if date -d "${gen%Z}+00:00" +%s >/dev/null 2>&1; then
                        echo "[时效] generated_at 可解析 OK"
                      else
                        echo "✗ generated_at 不可解析: $gen"; rc=1
                      fi
                      # HTML 必须出现该时间串（前端据此计算 age）
                      grep -qF "$gen" "$H" || { echo "✗ HTML 未出现 generated_at 时间串 $gen"; rc=1; }
                    fi
                    exit "$rc"
                '''
            }
        }
        stage('report-coverage') {
            steps {
                // m3.0.6 T2（E2）：HTML 必含"覆盖矩阵"块与三项标签（自检21项/评审流/隔离演练），
                // 并明确"总判 PASS 仅代表 22 项"边界文案。缺任一 → FAILURE。
                // 覆盖矩阵为信息项：drill.result 缺失时显示 unknown 不判红（本断言只校验结构标签存在）。
                // m3.0.7 T4（F4）：HTML 必含"采集时间"列与 24h 陈旧说明文案。
                sh '''
                    set -uo pipefail
                    H=/opt/orgflow/reports/latest.html
                    rc=0
                    [ -f "$H" ] || { echo "✗ 缺 $H"; exit 1; }
                    for kw in 覆盖矩阵 自检 22 项 feat-review-flow 隔离演练 verify-restore-drill "总判 PASS 仅代表 22 项" 采集时间; do
                      if grep -qF "$kw" "$H"; then echo "[覆盖] ✓ 含 $kw"; else echo "✗ HTML 缺覆盖矩阵标签: $kw"; rc=1; fi
                    done
                    # m3.0.6 T5（E4）：时效文案须为 6h 阈值（旧版 24h/数据已过期 视为过期实现）。
                    if grep -qF '超过 6 小时视为过期' "$H"; then echo "[时效] ✓ 6h 阈值文案存在"; else echo "✗ HTML 缺 6h 阈值文案"; rc=1; fi
                    # m3.0.9 T5（H5）：覆盖矩阵时间仅展示、不判红——不再强制旧 24h 红线文案，
                    # 改为要求"不设时间红线/不判红"说明存在（演练/评审流不因时间变红）。
                    if grep -qF '不设时间红线、不判红' "$H"; then echo "[采集] ✓ 时间仅展示不判红说明存在"; else echo "✗ HTML 缺'不设时间红线、不判红'说明"; rc=1; fi
                    exit "$rc"
                '''
            }
        }
        stage('report-signal-hidden') {
            steps {
                // m3.0.7 T2（F2）：信号点文件不得公网可读——旧路径与新 .internal/ 路径的
                // .auto_backup.signal/.coverage.signal 必须全 404；正常 latest.html 仍 200。
                // 经 Caddy 回环 + Host 头探测（与 verify-feature.sh urls 同法，不依赖公网抖动）。
                sh '''
                    set -uo pipefail
                    DEFAULTS=/opt/orgflow/config/defaults.env
                    PH="$(sed -n 's/^PUBLIC_HOST=//p' "$DEFAULTS" | head -1)"
                    PP="$(sed -n 's/^PUBLIC_PORT=//p' "$DEFAULTS" | head -1)"; PP="${PP:-18081}"
                    CI="$(sed -n 's/^IP_CADDY=//p' "$DEFAULTS" | head -1)"; CI="${CI:-192.168.90.10}"
                    rc=0
                    echo "[信号隐藏] Caddy 回环 http://$CI:$PP Host=$PH"
                    for p in \
                      /reports/selfcheck/.auto_backup.signal \
                      /reports/selfcheck/.coverage.signal \
                      /reports/selfcheck/.internal/.auto_backup.signal \
                      /reports/selfcheck/.internal/.coverage.signal; do
                        code="$(curl -s -o /dev/null -w '%{http_code}' -m 6 -H "Host: $PH" "http://$CI:$PP$p" 2>/dev/null)"
                        echo "  $p -> $code"
                        [ "$code" = "404" ] || { echo "✗ 信号点文件未 404: $p -> $code"; rc=1; }
                    done
                    code="$(curl -s -o /dev/null -w '%{http_code}' -m 6 -H "Host: $PH" "http://$CI:$PP/reports/selfcheck/latest.html" 2>/dev/null)"
                    echo "  /reports/selfcheck/latest.html -> $code"
                    [ "$code" = "200" ] || { echo "✗ 正常报告页非 200: $code"; rc=1; }
                    exit "$rc"
                '''
            }
        }
    }
    post { always { cleanWs() } }
}
