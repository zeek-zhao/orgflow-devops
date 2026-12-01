// Job DSL：verify-host-storage（M3.0.8 T2/G2 宿主底盘检查 Job）。
// 宿主脚本 scripts/check-host-storage.sh 在宿主执行三条断言并写信号到共享报告卷 .internal/，
// 本 Job 在 orgflow-agent 只读消费信号（agent 无 docker/tailscale CLI 与 docker.sock）。
// 断言：Docker Root Dir != /var/lib/docker、磁盘空闲 ≥10%、tailscaled/online/Funnel 三端口可达。
def pipelineText = new File('/opt/orgflow/ci/jenkins/pipelines/verify-host-storage.Jenkinsfile').text

pipelineJob('verify-host-storage') {
    description('宿主底盘检查（M3.0.8 T2）：Docker Root Dir 正确（非小分区）+ 磁盘空闲≥10% + tailscaled/online/Funnel 三端口回源；只读信号，无 docker.sock')
    logRotator { daysToKeep(7); numToKeep(20) }
    definition {
        cps {
            script(pipelineText)
            sandbox()
        }
    }
}
