// verify-host-storage（M3.0.8 T2 / G2）：宿主底盘检查（Docker Root Dir / 磁盘水位 / Tailscale+Funnel）。
// 宿主脚本 scripts/check-host-storage.sh 执行三条断言并写信号到共享报告卷 .internal/，
// 本 Job 在 orgflow-agent 只读消费该信号（agent 无 docker/tailscale CLI 与 docker.sock）。
// 判定：sig=1 且 status=PASS 且 ts 新鲜（≤30min）→ SUCCESS；否则 FAILURE。
// 失败时把 detail 打到 console（含 data-root 落回小分区的哨兵重启指引），供自检查看。
// 反证：宿主 EXPECT_DOCKER_ROOT=/var/lib/docker 或 DF_MOCK 低水位 → 信号 status=FAIL → 本 Job FAILURE。
pipeline {
    agent { label 'orgflow-agent' }
    options { timestamps(); timeout(time: 3, unit: 'MINUTES'); skipDefaultCheckout(true) }
    stages {
        stage('Verify host storage') {
            steps {
                sh '''
                    set -uo pipefail
                    S=/opt/orgflow/reports/.internal/.host_storage.signal
                    rc=0
                    if [ ! -f "$S" ]; then echo "✗ 缺底盘信号 $S（宿主未跑 scripts/check-host-storage.sh）"; exit 1; fi
                    line="$(cat "$S" 2>/dev/null | tr -d '\\r\\n')"
                    echo "[host-storage] 信号: $line"
                    # 解析 key=value|...（POSIX sh 兼容：tr 分行 + grep/cut，不用 here-string/数组）
                    kvline="$(printf '%s\n' "$line" | tr '|' '\n')"
                    get() { printf '%s\n' "$kvline" | grep "^$1=" | head -1 | cut -d= -f2-; }
                    sig="$(get sig)"; status="$(get status)"; ts="$(get ts)"
                    root="$(get root)"; free="$(get free)"; detail="$(get detail)"
                    echo "[host-storage] sig=$sig status=$status ts=$ts root=$root free=$free%"
                    [ "$sig" = "1" ] || { echo "✗ sig=$sig != 1（信号格式不符/旧版）"; rc=1; }
                    [ "$status" = "PASS" ] || { echo "✗ status=$status != PASS"; echo "  详情: $detail"; rc=1; }
                    [ -n "$ts" ] || { echo "✗ ts 缺失"; rc=1; }
                    # ts 新鲜度 ≤30min（agent 有 GNU date -d）
                    if [ -n "$ts" ]; then
                      tets=$(date -d "${ts%Z}+00:00" +%s 2>/dev/null || echo 0)
                      now=$(date -u +%s)
                      if [ "$tets" -le 0 ]; then echo "✗ ts 不可解析: $ts"; rc=1;
                      else
                        age=$(( (now - tets) / 60 ))
                        echo "[host-storage] 信号年龄 ${age}min（阈值 ≤30min）"
                        [ "$age" -le 30 ] || { echo "✗ 信号年龄 ${age}min >30min（陈旧，请宿主重跑 check-host-storage.sh）"; rc=1; }
                      fi
                    fi
                    if [ "$rc" -eq 0 ]; then
                      echo "✓ 宿主底盘检查通过（root=$root 空闲=$free% tailscale/funnel=OK）"
                    else
                      echo "✗ 宿主底盘检查失败——详情: $detail"
                    fi
                    exit "$rc"
                '''
            }
        }
    }
    post { always { cleanWs() } }
}
