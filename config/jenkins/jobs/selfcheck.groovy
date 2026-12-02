// Job DSL：selfcheck —— 自检编排 Job（M2.4 Phase3）。
// 跑在 controller（agent none），编排用 build 步骤调子 Job 不占 agent；
// 文件读写（清单/报告）用 node('built-in') 块在 controller 的 workspace 内完成。
def pipelineText = new File('/opt/orgflow/ci/jenkins/pipelines/selfcheck.Jenkinsfile').text

pipelineJob('selfcheck') {
    description('自检编排（M2.4）：按 ci/selfcheck/checks.tsv 调子 Job + 生成自包含 HTML/JSON 报告。参数 INCLUDE/EXCLUDE/NEGATIVE/TIMEOUT_MIN/SELFCHECK_RUN_ID（M3.0.7 信号身份）。')
    logRotator { daysToKeep(14); numToKeep(20) }
    parameters {
        stringParam('INCLUDE', '', '逗号分隔的 id；留空=全部')
        // M2.5 P2-2 / m3.0.9 T2：heavy 评审流默认不纳入常规自检（探针会推真实 change），需手动触发或随 verify-all HEAVY=1 执行，不设定时器。
        stringParam('EXCLUDE', 'feat-review-flow', '逗号分隔要跳过的 id；默认跳过 heavy 评审流（需手动触发/HEAVY=1，不设定时器）')
        booleanParam('NEGATIVE', false, '演示报告失败态：强制第一条判 FAIL，不影响真实子 Job')
        stringParam('TIMEOUT_MIN', '20', '总超时（分钟）')
        // M3.0.7 T1（F1）：本轮 run_id（<epoch>-<pid>），由 jenkins-trigger.sh pre-hook 传入；
        // selfcheck 读信号后比对 run_id 与 ts，判定信号是否本轮。UI 直接触发时留空→只校验 ts。
        stringParam('SELFCHECK_RUN_ID', '', '本轮运行标识（pre-hook 注入）；留空=仅校验信号 ts')
    }
    definition {
        cps {
            script(pipelineText)
            sandbox()
        }
    }
}
