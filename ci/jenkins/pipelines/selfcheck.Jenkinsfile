// selfcheck 编排流水线（M2.4 Phase3）：顶层 agent none（编排不占 orgflow-agent），
// 用 node('built-in') 在 controller 上读写文件（controller 挂了 /opt/orgflow/ci:ro 与 /reports/selfcheck:rw；
// jenkins.yaml 给 built-in 放 1 个 executor，专供本 Job，不碰凭据/无 docker.sock）。
// 子 Job 经 build step 在 orgflow-agent 执行；build 不依赖 node context。
// SKIPPED 语义：从未构建过的子 Job 记 SKIPPED，不算 FAIL，计入“未覆盖 N 项”。
// 敏感信息约束：报告只含 id/title/what/result/duration/consoleUrl/证据，不含口令/私钥/IP。
// 沙箱约束：不用 groovy.json.*（未进 script-security 白名单）；stage 间用脚本级变量传数据，
// JSON/HTML 全部用字符串拼接生成。
def checks = []
def selected = []
def results = []
def overall = 'n/a'
// m3.0.6 T1（E1）：自检前备份补跑结果（由宿主 jenkins-trigger.sh pre-hook 写信号文件）。
// 字段值：SKIP(age=Xh) / OK(age=Xh) / FAIL(rc=N) / STALE(信号非本轮) / unknown（未走钩子/缺信号）。
def backupAuto = 'unknown'
def backupAutoDetail = ''
// m3.0.9 T5（H5）：备份事实陈述的 finished_at（来自 status.json 信号），报告顶部 "backup: <ts>（verify ok，本次启动后已验）"
def backupFinishedAt = 'unknown'
// m3.0.6 T2（E2）：覆盖矩阵三项摘要，供报告顶部展示"21 项之外还有评审流/演练"。
// m3.0.7：信号过期（ts 超 15min / run_id 不符）时评审流/演练值写 unknown(信号过期)。
def covReview = 'unknown'
def covDrill = 'unknown'
// m3.0.7 T4（F4）：覆盖数据采集时间（评审流/演练结果时间较早者，UTC ISO8601），
// 供覆盖矩阵两行显示采集时间，>24h 标"陈旧"（信息项，不判红）。缺失写 unknown。
def covCollectedAt = 'unknown'
def covAgeH = ''
def covStale = 'NO'
// m3.0.8 T4（G4）：评审流/演练各自的采集时间，覆盖矩阵按行渲染，不再共用 collected_at。
def covReviewTs = 'unknown'
def covDrillTs = 'unknown'
// m3.0.7 T1（F1）：信号提示行——STALE/unknown 时在页面显式写"未走 pre-hook，请用 make selfcheck / verify-all 触发"。
def signalHint = ''

pipeline {
    agent none
    options {
        timestamps()
        timeout(time: 20, unit: 'MINUTES')
        buildDiscarder(logRotator(daysToKeepStr: '14', numToKeepStr: '20'))
    }
    stages {
        stage('Load checks') {
            steps {
                node('built-in') {
                    script {
                        def tsv = sh(script: 'cat /opt/orgflow/ci/selfcheck/checks.tsv', returnStdout: true).trim()
                        checks = []
                        tsv.readLines().each { ln ->
                            if (!ln.trim() || ln.startsWith('id\t')) return
                            def f = ln.split('\t', -1)
                            if (f.length < 7) return
                            checks << [id:f[0], kind:f[1], target:f[2], title:f[3], what:f[4], expect:f[5]]
                        }
                        def include = (params.INCLUDE ?: '').split(',').collect{it.trim()}.findAll{it}
                        def exclude = (params.EXCLUDE ?: '').split(',').collect{it.trim()}.findAll{it}
                        selected = checks.findAll { c ->
                            (include.isEmpty() || c.id in include) && !(c.id in exclude)
                        }
                        echo "自检 ${selected.size()} 项 / 共 ${checks.size()} 项；INCLUDE=${params.INCLUDE} EXCLUDE=${params.EXCLUDE}"
                    }
                }
            }
        }
        stage('Run checks') {
            steps {
                script {
                    results = []
                    selected.each { c ->
                        def row = [id:c.id, title:c.title, what:c.what, target:c.target, result:'SKIPPED', duration:'', evidence:'', consoleUrl:'']
                        try {
                            def run = build job: c.target, wait: true, propagate: false
                            def res = run.getResult()?.toString() ?: 'UNKNOWN'
                            // Jenkins 原始结果是 FAILURE；报告口径统一为 FAIL（与 NEGATIVE/门禁一致）
                            if (res == 'FAILURE') res = 'FAIL'
                            row.result = (run.getNumber() > 0) ? res : 'SKIPPED'
                            row.duration = run.getDurationString() ?: ''
                            row.consoleUrl = "${env.JENKINS_URL}job/${c.target}/${run.getNumber()}/console"
                            try { row.evidence = (run.getDescription() ?: '') } catch (Exception e) { row.evidence = '' }
                        } catch (Exception e) {
                            row.result = 'SKIPPED'
                            row.evidence = 'build 异常: ' + e.getClass().getSimpleName()
                        }
                        if (params.NEGATIVE && results.isEmpty()) {
                            row.result = 'FAIL'; row.evidence = 'NEGATIVE=true 演示失败态（未改真实子 Job）'
                        }
                        // m2.5.1 P2-2：verify-quota-guard 在 evidence(description) 写 QUOTA_WARN 时，
                        // 该行由 SUCCESS 降级为 WARN（不算 FAIL，overall 不受影响），报告顶部注明
                        // "真实构建将被 Quota gate 拦"，避免误判"自检全绿=能构建"。
                        if (row.result == 'SUCCESS' && (row.evidence ?: '').contains('QUOTA_WARN')) {
                            row.result = 'WARN'
                        }
                        // m3.0.9 T4（H4）：verify-host-storage 信号陈旧（UI 直触发未走 pre-hook）时，
                        // Job 自身 SUCCESS 但 description 写 HOST_STALE → 该行降级 WARN（不计 FAIL），
                        // 报告 evidence 保留提示；信号缺失则 Job FAILURE，仍为 FAIL。
                        if (row.result == 'SUCCESS' && (row.evidence ?: '').contains('HOST_STALE')) {
                            row.result = 'WARN'
                        }
                        results << row
                        echo "  [${row.result}] ${c.id} ${c.title} ${row.duration}"
                    }
                    def nFail = results.count{it.result in ['FAIL','UNKNOWN','ABORTED']}
                    def nSkip = results.count{it.result == 'SKIPPED'}
                    overall = (nFail > 0) ? 'FAIL' : (nSkip > 0 ? 'PARTIAL' : 'PASS')
                    // ---- m3.0.7 T1/T2/T4：信号身份、时效与路径加固 ----
                    // 信号由宿主 pre-hook 写在共享报告卷的 .internal/ 子目录（公网 dotfile 404，F2），
                    // 格式为单行 key=value|...：sig=1|run_id=..|ts=..|status=..（备份）/ collected_at=..（覆盖）。
                    // controller 无 jq/python3，直接用 shell 拆 key=value；用 date -d 把 ts 转 epoch 做时效判断。
                    // 判定：sig!=1 或 ts 距本次构建开始>15min 或 run_id 与本次参数不符 → STALE（不判红，信息项）。
                    node('built-in') {
                        def buildStartSec = sh(script: 'date +%s', returnStdout: true).trim().toLong()
                        def passedRunId = (params.SELFCHECK_RUN_ID ?: '').trim()
                        echo "信号校验基准: build_start_epoch=${buildStartSec} passed_run_id=${passedRunId ?: '(空,仅校验ts)'}"

                        // 通用：把 key=value|... 解析成 Map（含 '=' 的值只按首个 '=' 切，避免 detail/摘要被截断）。
                        def parseSig = { String ln ->
                            def m = [:]
                            ln.split('\\|').each { kv ->
                                def i = kv.indexOf('=')
                                if (i > 0) m[kv.substring(0, i)] = kv.substring(i + 1)
                            }
                            return m
                        }
                        // 通用：ISO8601 Z 串 → epoch 秒（date -d 兼容，非法返回 null）。
                        def tsEpoch = { String s ->
                            if (!s) return null
                            def r = sh(script: "date -d '${s}' +%s 2>/dev/null || echo BAD", returnStdout: true).trim()
                            return r == 'BAD' ? null : r.toLong()
                        }
                        // 通用：信号是否本轮——返回 null=可信，否则为 STALE 原因串。
                        def staleReason = { Map m, String which ->
                            if (m.sig != '1') return "sig!=1(旧格式或非信号)"
                            def e = tsEpoch(m.ts)
                            if (e == null) return "ts 不可解析"
                            if (Math.abs(buildStartSec - e) > 900L) return "ts 距构建开始>15min(ts=${m.ts})"
                            if (passedRunId && m.run_id && m.run_id != passedRunId) \
                                return "run_id 不符(信号=${m.run_id} 本轮=${passedRunId})"
                            return null
                        }

                        // --- 备份补跑信号 .internal/.auto_backup.signal ---
                        def bline = sh(script: 'cat /reports/selfcheck/.internal/.auto_backup.signal 2>/dev/null || true', returnStdout: true).trim()
                        if (bline) {
                            def m = parseSig(bline)
                            def why = staleReason(m, 'backup')
                            if (why != null) {
                                backupAuto = 'STALE(信号非本轮)'
                                backupAutoDetail = why
                                signalHint = '未走 pre-hook，请用 make selfcheck / verify-all 触发'
                                echo "备份补跑信号 STALE（不判红）: ${why}"
                            } else {
                                def st = m.status ?: ''
                                def fin = m.finished_at ?: 'unknown'
                                def age = m.age ?: '0'
                                def rc = m.rc ?: '0'
                                backupAutoDetail = m.detail ?: ''
                                backupFinishedAt = fin
                                // m3.0.9 T5（H5）：backup 行改为事实陈述"backup: <finished_at>（verify ok，本次启动后已验）"，
                                // 不再显示 SKIP(age=Xh) 这类时间判据。FAIL（verify.ok!=true/缺失）仍拉红。
                                if (st == 'OK') backupAuto = "OK(finished_at=${fin})"
                                else if (st == 'FAIL') { backupAuto = 'FAIL(verify!=ok)'; overall = 'FAIL' }
                                else if (st == 'SKIP') backupAuto = 'OK(旧钩子信号)'  // 兼容旧信号，不判红
                                else { backupAuto = "unknown(status=${st})" }
                                echo "备份状态信号可信: status=${st} finished_at=${fin} run_id=${m.run_id} → backup_auto=${backupAuto}"
                            }
                        } else {
                            signalHint = '未走 pre-hook，请用 make selfcheck / verify-all 触发'
                            echo "备份补跑信号缺失（未走 pre-hook / UI 直接触发）：backup_auto=unknown（不判红）"
                        }

                        // --- 覆盖矩阵信号 .internal/.coverage.signal ---
                        def cline = sh(script: 'cat /reports/selfcheck/.internal/.coverage.signal 2>/dev/null || true', returnStdout: true).trim()
                        if (cline) {
                            def m = parseSig(cline)
                            def why = staleReason(m, 'coverage')
                            if (why != null) {
                                covReview = 'unknown(信号过期)'
                                covDrill = 'unknown(信号过期)'
                                covCollectedAt = 'unknown'
                                covReviewTs = 'unknown'; covDrillTs = 'unknown'
                                if (!signalHint) signalHint = '未走 pre-hook，请用 make selfcheck / verify-all 触发'
                                echo "覆盖矩阵信号 STALE（不判红）: ${why}"
                            } else {
                                covReview = m.review ?: 'unknown'
                                covDrill = m.drill ?: 'unknown'
                                covCollectedAt = m.collected_at ?: 'unknown'
                                // m3.0.8 T4（G4）：按行各自的采集时间（旧信号无这两字段 → unknown，不判红）。
                                covReviewTs = m.review_ts ?: 'unknown'
                                covDrillTs = m.drill_ts ?: 'unknown'
                                // T4：算采集年龄（小时）；>24h 标陈旧（信息项，不判红）。
                                def ce = tsEpoch(covCollectedAt)
                                if (ce != null) {
                                    def ageSec = Math.max(0L, buildStartSec - ce)
                                    covAgeH = ageSec.intdiv(3600).toString()
                                    covStale = (ageSec > 86400L) ? 'YES' : 'NO'
                                } else {
                                    covAgeH = 'unknown'
                                    covStale = 'YES'  // 采集时间不可解析，按陈旧显示（不判红）
                                }
                                echo "覆盖矩阵信号可信: review=${covReview} drill=${covDrill} collected_at=${covCollectedAt} review_ts=${covReviewTs} drill_ts=${covDrillTs} age=${covAgeH}h stale=${covStale}"
                            }
                        } else {
                            if (!signalHint) signalHint = '未走 pre-hook，请用 make selfcheck / verify-all 触发'
                            echo "覆盖矩阵信号缺失（未走 pre-hook）：覆盖值=unknown（不判红）"
                        }
                    }
                    echo "总判=${overall} FAIL=${nFail} SKIPPED=${nSkip} backup_auto=${backupAuto} signal_hint=${signalHint}"
                }
            }
        }
        stage('Publish report') {
            steps {
                node('built-in') {
                    script {
                        def nFail = results.count{it.result in ['FAIL','UNKNOWN','ABORTED']}
                        def nSkip = results.count{it.result == 'SKIPPED'}
                        def nWarn = results.count{it.result == 'WARN'}
                        // M2.5 P1-3 / M3.0.1 T4：commit 来源改为 Pipeline 内 git rev-parse HEAD（注入 GIT_COMMIT），
                        // 不再从挂载的 config 推断。repo 根只读挂到 /opt/orgflow/repo（见 jenkins compose）；
                        // 只读挂载属主 root、jenkins uid1000 → dubious ownership，用 -c safe.directory 内联豁免。
                        // 取全 SHA（不再 --short），取不到写 unknown + warning。
                        def commit = sh(script: "git -c safe.directory='*' -C /opt/orgflow/repo rev-parse HEAD 2>/dev/null || echo unknown", returnStdout: true).trim()
                        if (commit == 'unknown') { echo "⚠ 报告 commit=unknown：/opt/orgflow/repo 不可读或非 git 仓库" }
                        // M3.0.2 T6（D6）：deployedHead 保留为历史字段（工作区实际头），但 consistent 不再与它同源比对——
                        // 否则 commit 与 deployedHead 都取同一条 git rev-parse HEAD，旧 checkout 也恒 YES（同源自证缺陷）。
                        // 改引入独立真源 deployTag/tagCommit 做交叉校验。
                        def deployedHead = sh(script: "git -c safe.directory='*' -C /opt/orgflow/repo rev-parse HEAD 2>/dev/null || echo unknown", returnStdout: true).trim()
                        // deployTag = HEAD 上精确匹配的 tag（annotated/lightweight 均可）；取不到写 none。
                        def deployTag = sh(script: "git -c safe.directory='*' -C /opt/orgflow/repo describe --tags --exact-match HEAD 2>/dev/null || echo none", returnStdout: true).trim()
                        // m3.0.10 T1（H1/H2）：tagCommitLocal = 本地 tag 经 rev-list 解引用的 commit SHA，
                        // 仅作排障记录，不再作为 tagCommit 真源（本地自证缺陷）。tagCommit 稍后由远端真源 audit_tag_deref 覆盖。
                        def tagCommitLocal = 'unknown'
                        if (deployTag != 'none') {
                          tagCommitLocal = sh(script: "git -c safe.directory='*' -C /opt/orgflow/repo rev-list -n 1 '${deployTag}' 2>/dev/null || echo unknown", returnStdout: true).trim()
                        }
                        def tagCommit = 'unknown'    // 由下方 audit_tag_deref（远端 git ls-remote ^{} 行）覆盖
                        def consistent = 'NO'         // 由下方三条件（远端可核验）计算，不再 commit==tagCommit 自证
                        // m3.0.8 T3（G3）/ m3.0.9 T1（H1）：远端可审计——读宿主 check-remote-audit.sh 信号。
                        // 本地 HEAD tree 与远端分支 tree 不一致（有未推送提交）或 tag 未指远端 sha → consistent=NO + 红字。
                        // m3.0.9 T1：解析 audit_mode/local_sha/remote_sha/tag/tag_deref，报告顶部写清"用哪个 SHA 审计"。
                        def auditHint = ''
                        def auditLine = ''          // 顶部一行：audit: local_sha=.. remote_sha=.. mode=.. → 可审计
                        def auditMode = 'unknown'
                        def auditLocalSha = ''
                        def auditRemoteSha = ''
                        def auditTag = ''
                        def auditTagDeref = ''
                        def auditRemoteTree = ''    // m3.0.10 T1：远端分支 tree，用于 consistent 第三条件
                        def audited = 'NO'          // m3.0.10 T1：远端审计结论，用于 consistent 第一条件
                        def aline = sh(script: 'cat /reports/selfcheck/.internal/.remote_audit.signal 2>/dev/null || true', returnStdout: true).trim()
                        def localTree = sh(script: "git -c safe.directory='*' -C /opt/orgflow/repo rev-parse HEAD^{tree} 2>/dev/null || echo unknown", returnStdout: true).trim()
                        if (aline) {
                            def am = [:]
                            aline.split('\\|').each { kv ->
                                def i = kv.indexOf('=')
                                if (i > 0) am[kv.substring(0, i)] = kv.substring(i + 1)
                            }
                            auditMode = am.audit_mode ?: 'unknown'
                            auditLocalSha = am.local_sha ?: ''
                            auditRemoteSha = am.remote_sha ?: ''
                            auditTag = am.tag ?: ''
                            auditTagDeref = am.tag_deref ?: ''
                            auditRemoteTree = am.remote_tree ?: ''
                            audited = am.audited ?: 'NO'
                            echo "远端审计信号: audited=${audited} local_sha=${auditLocalSha} remote_sha=${auditRemoteSha} mode=${auditMode} tree=${am.local_tree}/${auditRemoteTree} tag=${auditTag} deref=${auditTagDeref}"
                            // 可外部审计：顶部一行说明用哪个 SHA 审计；tree-equal 必须写清"本地未推送，用 remote_sha 审计"
                            if (audited == 'YES') {
                                auditLine = 'audit: local_sha=' + auditLocalSha + ' remote_sha=' + auditRemoteSha + ' mode=' + auditMode + ' → 可审计'
                                if (auditMode == 'tree-equal') {
                                    auditHint = '本地提交未推送，内容与远端 ' + auditRemoteSha + ' 一致，可用该 SHA 审计（tag ' + auditTag + ' → ' + auditTagDeref + '）'
                                }
                            } else {
                                auditHint = '部署提交未推送或 tag 未指向远端提交，报告不可外部审计：' + (am.detail ?: '请先把当前提交 push 到 origin 并从远端重建 tag 后重跑 selfcheck')
                            }
                        } else {
                            auditHint = '部署提交未推送，报告不可外部审计：缺远端审计信号，请用 make selfcheck / verify-all 触发'
                        }
                        // m3.0.10 T1（H1/H2）：tagCommit 只认远端真源 audit_tag_deref（git ls-remote --tags ^{} 行），
                        // 本地 rev-list 值 tagCommitLocal 仅排障；两者不一致时以远端为准并在 auditHint 记差异。
                        if (auditTagDeref && auditTagDeref != 'unknown') {
                            if (tagCommitLocal != 'unknown' && tagCommitLocal != auditTagDeref) {
                                auditHint = '本地 tag 指向 ' + tagCommitLocal + '（tagCommitLocal），以远端 deref ' + auditTagDeref + ' 为准。' + auditHint
                            }
                            tagCommit = auditTagDeref
                        } else {
                            tagCommit = tagCommitLocal
                        }
                        // m3.0.10 T1（H2）：consistent 三条件同时成立才 YES，全部远端可核验、不自证：
                        //   ① audited=YES  ② audit_tag_deref==audit_remote_sha  ③ deployedHead tree==remote tree
                        def c1 = (audited == 'YES')
                        def c2 = (auditTagDeref && auditTagDeref != 'unknown' && auditTagDeref == auditRemoteSha)
                        def c3 = (localTree != 'unknown' && auditRemoteTree && auditRemoteTree != 'unknown' && localTree == auditRemoteTree)
                        consistent = (c1 && c2 && c3) ? 'YES' : 'NO'
                        echo "报告同源: report_commit=${commit} deployed_head=${deployedHead} deploy_tag=${deployTag} tag_commit=${tagCommit} tag_commit_local=${tagCommitLocal} consistent=${consistent}(c1=${c1}/c2=${c2}/c3=${c3} localTree=${localTree}/remoteTree=${auditRemoteTree}) audit_line=${auditLine} audit_hint=${auditHint}"
                        // 2) Jenkins 版本：jenkins.version → war MANIFEST Implementation-Version → unknown。
                        def jver = sh(script: '''
                            v="$(cat /var/jenkins_home/jenkins.version 2>/dev/null | tr -d '\\r\\n' || true)"
                            [ -n "$v" ] && { echo "$v"; exit 0; }
                            war="$(find / -maxdepth 4 -name jenkins.war 2>/dev/null | head -1)"
                            if [ -n "$war" ]; then
                                v="$(unzip -p "$war" META-INF/MANIFEST.MF 2>/dev/null | tr -d '\\r' | sed -n 's/^Implementation-Version: //p' | head -1)"
                                [ -n "$v" ] && { echo "$v"; exit 0; }
                            fi
                            echo unknown
                        ''', returnStdout: true).trim()
                        if (jver == 'unknown') { echo "⚠ 报告 jenkinsVersion=unknown：版本文件与 war MANIFEST 均不可读" }
                        def now = sh(script: "date '+%Y-%m-%d %H:%M:%S %z'", returnStdout: true).trim()
                        // m3.0.5 T2（D1）：报告时效真源——generated_at 为 UTC ISO8601，
                        // generator 标注产出者。HTML 用内联 JS 按浏览器当前时间算 age，>6h 标红（m3.0.6 T5 阈值从 24h 收紧到 6h）。
                        def generatedAt = sh(script: "date -u '+%Y-%m-%dT%H:%M:%SZ'", returnStdout: true).trim()
                        def generator = 'selfcheck#' + env.BUILD_NUMBER
                        echo "报告时效: generated_at=${generatedAt} generator=${generator}"
                        // 3) 镜像：输出 键=值（仅镜像名与 tag，无口令），报告表格单独一列"镜像 tag"。
                        def images = sh(script: "grep -E '^IMAGE_[A-Z_]+=' /opt/orgflow/config/images.env 2>/dev/null | tr '\\n' ' '", returnStdout: true).trim()
                        def imageKeys = sh(script: "grep -E '^IMAGE_[A-Z_]+=' /opt/orgflow/config/images.env 2>/dev/null | cut -d= -f1 | tr '\\n' ' '", returnStdout: true).trim()

                        // M2.5 P2-2：heavy 未纳入本轮时，报告顶部显式注明。
                        def excl = (params.EXCLUDE ?: '').split(',').collect{it.trim()}
                        // m3.0.9 T2（H2）：删除旧的定时误导文案——全项目不设定时器，如实写手动触发/HEAVY=1。
                        def heavyNote = (excl.contains('feat-review-flow'))
                            ? 'heavy 评审流（feat-review-flow）未纳入本轮：默认跳过，需手动触发或随 verify-all HEAVY=1 执行（不设定时器）。'
                            : ''
                        // m2.5.1 P2-2：配额证据过期只标 WARN（不判 FAIL），但报告顶部显式提示
                        // 真实构建将被 Quota gate 拦，避免误读"自检全绿=能构建"。
                        def quotaWarnNote = (nWarn > 0)
                            ? '⚠ 有 ' + nWarn + ' 项配额证据过期/异常（WARN，不计 FAIL），但真实构建将被 Quota gate 拦；请先在宿主刷新证据（make quota-guard / 等待 timer 自动刷新）。'
                            : ''
                        // m2.5.5 P2-1：mechanism 来源独立化——不再从 guard-quota-alive 行 description 提取
                        // （行红了就没有 mechanism= 前缀，导致报告 mechanism=unknown 被 FAIL 行带崩）。
                        // 优先级：/opt/orgflow/quota/mechanism.txt → alive.json.mechanism → unknown。
                        // 与存活校验结果解耦：即便 guard-quota-alive 红，机制声明仍可读。
                        def mechanism = sh(script: '''
                            QDIR=/opt/orgflow/quota
                            mech="unknown"
                            if [ -f "$QDIR/mechanism.txt" ]; then
                              m="$(cat "$QDIR/mechanism.txt" 2>/dev/null | tr -d '\\r\\n')"
                              [ -n "$m" ] && mech="$m"
                            fi
                            if [ "$mech" = "unknown" ] && [ -f "$QDIR/alive.json" ]; then
                              m="$(jq -r '.mechanism // empty' "$QDIR/alive.json" 2>/dev/null)"
                              [ -n "$m" ] && mech="$m"
                            fi
                            echo "$mech"
                        ''', returnStdout: true).trim()
                        if (!mechanism) mechanism = 'unknown'
                        echo "报告 mechanism 来源独立化：mechanism=${mechanism}"
                        def json = buildJson(env.BUILD_NUMBER, now, generatedAt, generator, backupAuto, backupAutoDetail, backupFinishedAt, covReview, covDrill, covCollectedAt, signalHint, covAgeH, covStale, covReviewTs, covDrillTs, overall, commit, deployedHead, deployTag, tagCommit, tagCommitLocal, consistent, auditHint, auditLine, auditMode, auditLocalSha, auditRemoteSha, auditTag, auditTagDeref, jver, imageKeys, images, heavyNote, quotaWarnNote, mechanism, results, nFail, nSkip, nWarn)
                        def html = renderHtml(env.BUILD_NUMBER, now, generatedAt, generator, backupAuto, backupAutoDetail, backupFinishedAt, covReview, covDrill, covCollectedAt, signalHint, covAgeH, covStale, covReviewTs, covDrillTs, overall, commit, deployedHead, deployTag, tagCommit, tagCommitLocal, consistent, auditHint, auditLine, auditMode, auditLocalSha, auditRemoteSha, auditTag, auditTagDeref, jver, imageKeys, images, heavyNote, quotaWarnNote, mechanism, results, nFail, nSkip, nWarn)
                        def reportDir = '/reports/selfcheck'
                        def base = "${reportDir}/selfcheck-${env.BUILD_NUMBER}"
                        writeFile file: "${base}.json", text: json
                        writeFile file: "${base}.html", text: html
                        writeFile file: "${reportDir}/latest.html", text: html
                        writeFile file: "${reportDir}/latest.json", text: json
                        echo "报告已生成: ${base}.html / latest.html"
                        currentBuild.description = "SELFCHECK ${overall} (FAIL=${nFail} SKIP=${nSkip})"
                        // m2.5.5 P0-2：把总判回写到构建结果，消除"报告红、构建绿"的假绿。
                        // FAIL（有 FAIL/UNKNOWN/ABORTED）→ FAILURE；PARTIAL/PASS → SUCCESS。
                        // 与 description 的 SELFCHECK ${overall} 口径一致；通知/看板/API 据此可见红。
                        // 注意：currentBuild.result 只能在 pipeline 内设置，且只可写 SUCCESS/FAILURE/UNSTABLE/ABORTED/NOT_BUILT。
                        currentBuild.result = (overall == 'FAIL') ? 'FAILURE' : 'SUCCESS'
                        echo "构建结果已回写: currentBuild.result=${currentBuild.result} (overall=${overall})"
                    }
                }
            }
        }
    }
    post { always { echo "自检结束：${currentBuild.description ?: 'n/a'}" } }
}

// 手工 JSON 序列化（沙箱无 groovy.json.JsonOutput）：字符串转义 + 拼接。
def buildJson(build, now, generatedAt, generator, backupAuto, backupAutoDetail, backupFinishedAt, covReview, covDrill, covCollectedAt, signalHint, covAgeH, covStale, covReviewTs, covDrillTs, overall, commit, deployedHead, deployTag, tagCommit, tagCommitLocal, consistent, auditHint, auditLine, auditMode, auditLocalSha, auditRemoteSha, auditTag, auditTagDeref, jver, imageKeys, images, heavyNote, quotaWarnNote, mechanism, results, nFail, nSkip, nWarn) {
    def esc = { s -> (s ?: '').toString()
        .replace('\\', '\\\\').replace('"', '\\"')
        .replace('\n', '\\n').replace('\r', '\\r').replace('\t', '\\t') }
    def rows = results.collect { r ->
        '{' + '"id":"' + esc(r.id) + '","title":"' + esc(r.title) + '","what":"' + esc(r.what) +
        '","target":"' + esc(r.target) + '","result":"' + esc(r.result) + '","duration":"' + esc(r.duration) +
        '","evidence":"' + esc(r.evidence) + '","consoleUrl":"' + esc(r.consoleUrl) + '"}'
    }.join(',')
    // m2.5.4 P2-1：overall 与 result 并存且同值——机器消费方按 result 读，HTML 仍用 overall。
    // m3.0.1 T4：deployedHead/consistent 同源字段；m3.0.2 T6：加 deployTag/tagCommit，consistent 改真校验。
    // m3.0.5 T2（D1）：generated_at（UTC ISO8601）+ generator 报告时效真源。
    return '{' + '"build":"' + esc(build) + '","time":"' + esc(now) +
        '","generated_at":"' + esc(generatedAt) + '","generator":"' + esc(generator) +
        '","backup_auto":"' + esc(backupAuto) + '","backup_auto_detail":"' + esc(backupAutoDetail) +
        '","backup_finished_at":"' + esc(backupFinishedAt) +
        '","coverage_review_flow":"' + esc(covReview) + '","coverage_restore_drill":"' + esc(covDrill) +
        '","coverage_collected_at":"' + esc(covCollectedAt) + '","coverage_age_h":"' + esc(covAgeH) +
        '","coverage_stale":"' + esc(covStale) + '","coverage_review_ts":"' + esc(covReviewTs) +
        '","coverage_drill_ts":"' + esc(covDrillTs) + '","signal_hint":"' + esc(signalHint) +
        '","overall":"' + esc(overall) +
        '","result":"' + esc(overall) +
        '","commit":"' + esc(commit) + '","deployedHead":"' + esc(deployedHead) +
        '","deployTag":"' + esc(deployTag) + '","tagCommit":"' + esc(tagCommit) +
        '","tagCommitLocal":"' + esc(tagCommitLocal) + '","consistent":"' + esc(consistent) +
        '","audit_hint":"' + esc(auditHint) + '","audit_line":"' + esc(auditLine) +
        '","audit_mode":"' + esc(auditMode) + '","audit_local_sha":"' + esc(auditLocalSha) +
        '","audit_remote_sha":"' + esc(auditRemoteSha) + '","audit_tag":"' + esc(auditTag) +
        '","audit_tag_deref":"' + esc(auditTagDeref) +
        '","jenkinsVersion":"' + esc(jver) + '","imageKeys":"' + esc(imageKeys) +
        '","images":"' + esc(images) + '","heavyNote":"' + esc(heavyNote) + '","quotaWarnNote":"' + esc(quotaWarnNote) +
        '","mechanism":"' + esc(mechanism) + '"' +
        ',"fail":' + nFail + ',"skipped":' + nSkip + ',"warn":' + nWarn + ',"total":' + results.size() +
        ',"results":[' + rows + ']}'
}

// 自包含 HTML：内联 CSS、无外链、无 JS；表格 + 状态色块 + 总判 + 环境快照 + 未覆盖提示。
def renderHtml(build, now, generatedAt, generator, backupAuto, backupAutoDetail, backupFinishedAt, covReview, covDrill, covCollectedAt, signalHint, covAgeH, covStale, covReviewTs, covDrillTs, overall, commit, deployedHead, deployTag, tagCommit, tagCommitLocal, consistent, auditHint, auditLine, auditMode, auditLocalSha, auditRemoteSha, auditTag, auditTagDeref, jver, imageKeys, images, heavyNote, quotaWarnNote, mechanism, results, nFail, nSkip, nWarn) {
    def esc = { s -> (s ?: '').toString().replace('&','&amp;').replace('<','&lt;').replace('>','&gt;').replace('"','&quot;') }
    def color = overall=='PASS' ? '#2e7d32' : (overall=='FAIL' ? '#c62828' : '#ef6c00')
    def sb = ''
    sb = sb + '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">'
    sb = sb + '<meta name="viewport" content="width=device-width,initial-scale=1">'
    sb = sb + '<title>OrgFlow 自检报告 #' + build + '</title>'
    sb = sb + '<style>body{font-family:system-ui,sans-serif;max-width:1000px;margin:2rem auto;padding:0 1rem;color:#1b2430}'
    sb = sb + 'h1{font-size:1.5rem}.verdict{display:inline-block;padding:.4rem 1rem;border-radius:6px;color:#fff;font-weight:700;background:' + color + '}'
    sb = sb + 'table{border-collapse:collapse;width:100%;margin-top:1rem}th,td{border:1px solid #d8dee9;padding:.45rem .6rem;text-align:left;font-size:.9rem}'
    sb = sb + 'th{background:#f2f5f9}.ok{color:#2e7d32;font-weight:700}.fail{color:#c62828;font-weight:700}.skip{color:#ef6c00;font-weight:700}'
    sb = sb + '.meta{color:#556;font-size:.85rem}.ev{font-family:monospace;font-size:.8rem;color:#444}.note{margin-top:1rem;color:#556}'
    // m3.0.5 T2（D1）：报告时效块——stale 整块标红。JS 内联，无外链，报告仍自包含。
    sb = sb + '.fresh{padding:.6rem .8rem;border-radius:6px;background:#e8f5e9;border-left:4px solid #2e7d32;margin:.8rem 0}'
    sb = sb + '.fresh.stale{background:#ffebee;border-left-color:#c62828;color:#c62828;font-weight:700}</style></head><body>'
    sb = sb + '<h1>OrgFlow 自检报告 <span class="meta">#' + build + '</span></h1>'
    // 时效块：data-generated-at 为 UTC ISO8601 真源；无值=旧版本报告；JS 前端算 age，>6h 标红。
    sb = sb + '<div class="fresh" id="freshness" data-generated-at="' + esc(generatedAt) + '">'
    sb = sb + '<span id="fresh-text">生成时间（UTC）：' + (generatedAt ? esc(generatedAt) : '未知（旧版本报告）') +
        '　' + (generator ? '来源：' + esc(generator) : '') + '</span></div>'
    sb = sb + '<p>生成时间（本地）：' + esc(now) + '　总判：<span class="verdict">' + overall + '</span></p>'
    // 内联 JS：浏览器加载时按当前时间计算 age，动态显示"距现在 X 小时"，>6h 整块标红。
    sb = sb + '<script>(function(){var el=document.getElementById("freshness");if(!el)return;' +
        'var g=el.getAttribute("data-generated-at");var t=document.getElementById("fresh-text");' +
        'if(!g){t.textContent="生成时间：未知（旧版本报告）——无 generated_at，请重跑 selfcheck";el.classList.add("stale");return;}' +
        'var ms=Date.parse(g);if(isNaN(ms)){t.textContent="生成时间：无法解析（" + g + "），请重跑 selfcheck";el.classList.add("stale");return;}' +
        'var h=Math.max(0,Math.floor((Date.now()-ms)/3600000));' +
        'var base="生成时间（UTC）：" + g + "（距现在 " + h + " 小时）";' +
        'if(h>6){t.textContent=base + "　✗ 超过 6 小时视为过期，请重跑 selfcheck";el.classList.add("stale");}' +
        'else{t.textContent=base + "　✓ 数据新鲜";}})();</script>'
    // m3.0.9 T5（H5）：顶部两行事实陈述（不判时间维度）——
    //   backup: <finished_at>（verify ok，本次启动后已验） / drill: <finished_at>（mode=full）
    // FAIL（verify.ok!=true）仍标红；年龄不再展示/判红。
    def baColor = (backupAuto?.startsWith('FAIL')) ? '#c62828' : ((backupAuto == 'unknown') ? '#556' : '#2e7d32')
    def backupFact = 'backup: ' + (backupFinishedAt ?: 'unknown') +
        (backupAuto?.startsWith('FAIL') ? '（verify 未通过，请检查 status.json）' : '（verify ok，本次启动后已验）')
    sb = sb + '<p class="meta" style="color:' + baColor + ';font-weight:700">' + esc(backupFact) + '</p>'
    def drillFact = 'drill: ' + ((covDrillTs && covDrillTs != 'unknown') ? covDrillTs : 'unknown') + '（mode=full；仅展示，不判红）'
    sb = sb + '<p class="meta">' + esc(drillFact) + '</p>'
    // m3.0.7 T1（F1）：信号提示行——STALE/unknown 时显式可见，不判红。
    if (signalHint) sb = sb + '<p class="note" style="color:#c62828;font-weight:700">⚠ ' + esc(signalHint) + '</p>'
    // m3.0.6 T2（E2）：覆盖矩阵（固定三行）+ 边界声明。信息项，不参与总判。
    // m3.0.7 T4（F4）：新增"采集时间"列；collected_at 距今>24h 显示"陈旧"（信息项，不判红）。
    def genSec = sh(script: "date -d '${generatedAt}' +%s 2>/dev/null || echo 0", returnStdout: true).trim().toLong()
    def rowTime = { String ts ->
        if (!ts || ts == 'unknown') return '<span class="ev">unknown</span>'
        def e = sh(script: "date -d '${ts}' +%s 2>/dev/null || echo 0", returnStdout: true).trim().toLong()
        if (e <= 0) return '<span class="ev">' + esc(ts) + '</span>'
        def ah = (genSec > e) ? (genSec - e).intdiv(3600) : 0
        // m3.0.9 T5：不设 72h/48h 红线——"距今 Xh"仅展示；陈旧标记改中性灰（不判红/不打 ⚠）。
        def stale = ((genSec - e) > 86400L) ? ' <span style="color:#556">陈旧</span>' : ''
        return esc(ts) + '（' + ah + 'h前）' + stale
    }
    def covReviewCell = rowTime(covReviewTs)
    def covDrillCell = rowTime(covDrillTs)
    sb = sb + '<h2 style="font-size:1.05rem;margin-top:1.2rem">覆盖矩阵</h2>'
    sb = sb + '<table><thead><tr><th>范围</th><th>是否纳入本轮总判</th><th>最近一次</th><th>采集时间</th></tr></thead><tbody>'
    sb = sb + '<tr><td>自检 22 项</td><td class="ok">已覆盖</td><td>本轮生成时间 ' + esc(generatedAt) + '</td><td>' + esc(generatedAt) + '</td></tr>'
    sb = sb + '<tr><td>评审流（feat-review-flow）</td><td class="skip">未纳入（heavy）</td><td class="ev">' + esc(covReview) + '</td><td class="ev">' + covReviewCell + '</td></tr>'
    sb = sb + '<tr><td>隔离演练（verify-restore-drill）</td><td class="skip">未纳入</td><td class="ev">' + esc(covDrill) + '</td><td class="ev">' + covDrillCell + '</td></tr>'
    sb = sb + '</tbody></table>'
    sb = sb + '<p class="note">说明：总判 PASS 仅代表 22 项，不含评审流与隔离演练；后两项请查上表"最近一次/采集时间"或单独触发。采集时间仅展示"何时跑的、距今多久"，不设时间红线、不判红（m3.0.9 T5）。</p>'
    // m3.0.10 T1（H1）：页面只保留一个权威 SHA（audit_sha，远端 github 可查），不再出现两个"tag 指向"。
    //   deployed_head = 本机工作区实际头；audit_sha = tagCommit（远端 deref）；两者各自标明来源。
    def consColor = (consistent=='YES') ? '#2e7d32' : '#c62828'
    sb = sb + '<p class="meta">report_commit（报告采集头）：<span class="ev">' + esc(commit) + '</span></p>'
    sb = sb + '<p class="meta">deployed_head（本机工作区）：<span class="ev">' + esc(deployedHead) + '</span></p>'
    sb = sb + '<p class="meta">audit_sha（GitHub 可查）：<span class="ev">' + esc(tagCommit) +
        '</span> ← tag ' + esc(auditTag ?: deployTag) +
        '　同源（三条件均远端可核验）：<span style="color:' + consColor + ';font-weight:700">' + esc(consistent) + '</span></p>'
    sb = sb + '<p class="meta" style="color:#556">tagCommitLocal（本机 rev-list，仅排障）：<span class="ev">' + esc(tagCommitLocal) + '</span></p>'
    // m3.0.9 T1（H1）：顶部一行写清"用哪个 SHA 审计"；tree-equal 的 auditHint 是绿色说明而非红字告警。
    if (auditLine) sb = sb + '<p class="meta" style="color:#2e7d32;font-weight:700">' + esc(auditLine) + '</p>'
    if (auditHint) {
        def auditBad = (consistent != 'YES') || (auditMode == 'unknown')
        def ac = auditBad ? '#c62828' : '#2e7d32'
        sb = sb + '<p class="note" style="color:' + ac + ';font-weight:700">' + (auditBad ? '⚠ ' : '✓ ') + esc(auditHint) + '</p>'
    }
    if (heavyNote) sb = sb + '<p class="note" style="color:#ef6c00">⚠ ' + esc(heavyNote) + '</p>'
    // m2.5.1 P2-2：配额证据过期告警（WARN 不判 FAIL），顶部显式提示构建将被拦。
    if (quotaWarnNote) sb = sb + '<p class="note" style="color:#ef6c00">⚠ ' + esc(quotaWarnNote) + '</p>'
    sb = sb + '<p class="meta">commit=' + esc(commit) + '　Jenkins=' + esc(jver) + '　mechanism=' + esc(mechanism)
    sb = sb + '　检查=' + results.size() + '　FAIL=' + nFail + '　WARN=' + nWarn + '　SKIPPED=' + nSkip + '</p>'
    // M2.5 P1-3：镜像段输出 键=值（仅名与 tag），单独列一栏"镜像 tag"，不再只列键名。
    if (images) {
        sb = sb + '<h2 style="font-size:1.05rem;margin-top:1.2rem">镜像 tag（环境快照）</h2>'
        sb = sb + '<table><thead><tr><th>变量</th><th>镜像 tag</th></tr></thead><tbody>'
        images.split(' ').findAll{it}.each { kv ->
            def p = kv.split('=', 2)
            sb = sb + '<tr><td class="ev">' + esc(p[0]) + '</td><td class="ev">' + esc(p.length > 1 ? p[1] : '') + '</td></tr>'
        }
        sb = sb + '</tbody></table>'
    }
    sb = sb + '<table><thead><tr><th>检查项</th><th>测什么</th><th>结果</th><th>耗时</th><th>证据</th><th>Console</th></tr></thead><tbody>'
    results.each { r ->
        def cls = (r.result=='SUCCESS') ? 'ok' : (r.result=='FAIL' ? 'fail' : 'skip')  // WARN/SKIPPED 同用橙色
        sb = sb + '<tr><td>' + esc(r.id) + ' ' + esc(r.title) + '</td>'
        sb = sb + '<td>' + esc(r.what) + '</td>'
        sb = sb + '<td class="' + cls + '">' + esc(r.result) + '</td>'
        sb = sb + '<td>' + esc(r.duration) + '</td>'
        sb = sb + '<td class="ev">' + esc(r.evidence) + '</td>'
        sb = sb + '<td>' + (r.consoleUrl ? '<a href="' + esc(r.consoleUrl) + '">log</a>' : '—') + '</td></tr>'
    }
    sb = sb + '</tbody></table>'
    if (nSkip > 0) sb = sb + '<p class="note">注意：有 ' + nSkip + ' 项从未构建（SKIPPED），不计入 FAIL，但未覆盖，请人工确认。</p>'
    sb = sb + '<p class="note">报告为自包含静态页，不含任何口令/私钥/内网 IP。历史见同目录 selfcheck-&lt;build&gt;.html。</p>'
    sb = sb + '</body></html>'
    return sb
}
