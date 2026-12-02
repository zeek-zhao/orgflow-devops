// verify-host-storage（M3.0.8 T2 / G2，M3.0.9 T3/T4）：宿主底盘检查（Docker Root Dir / 磁盘水位 / Tailscale+Funnel）。
// 宿主脚本 scripts/check-host-storage.sh 执行三条断言并写信号到共享报告卷 .internal/，
// 本 Job 在 orgflow-agent 只读消费该信号（agent 无 docker/tailscale CLI 与 docker.sock）。
//
// 判定（m3.0.9 T3/T4）：
//   - 信号文件缺失 → FAILURE（"没人跑过"不能被当通过）；
//   - sig!=1 / status!=PASS → FAILURE（真故障，detail 打到 console）；
//   - 信号年龄 >30min（UI 直触发、未走 pre-hook）→ Job SUCCESS，但 currentBuild.description 写
//     HOST_STALE(Xmin) 提示；selfcheck 读到后把该行降级为 WARN（不计 FAIL，报告带提示）。
//   - 正常（新鲜且 PASS）→ description 写 HOST_OK root=.. free=.. tailscale=online funnel=443/8443/10000，
//     selfcheck 报告该行 evidence 显示此摘要（与 quota/backup 行同口径）。
// 反证：宿主 EXPECT_DOCKER_ROOT=/var/lib/docker 或 DF_MOCK 低水位 → status=FAIL → 本 Job FAILURE。
pipeline {
    agent { label 'orgflow-agent' }
    options { timestamps(); timeout(time: 3, unit: 'MINUTES'); skipDefaultCheckout(true) }
    stages {
        stage('Verify host storage') {
            steps {
                sh '''
                    set -uo pipefail
                    S=/opt/orgflow/reports/.internal/.host_storage.signal
                    D=/tmp/host_desc.txt
                    : > "$D"
                    rc=0; stale=0
                    if [ ! -f "$S" ]; then
                      echo "✗ 缺底盘信号 $S（宿主未跑 scripts/check-host-storage.sh）"
                      echo "HOST_FAIL missing-signal" > "$D"
                      exit 1
                    fi
                    line="$(cat "$S" 2>/dev/null | tr -d '\\r\\n')"
                    echo "[host-storage] 信号: $line"
                    # 解析 key=value|...（POSIX sh 兼容：tr 分行 + grep/cut，不用 here-string/数组）
                    kvline="$(printf '%s\\n' "$line" | tr '|' '\\n')"
                    get() { printf '%s\\n' "$kvline" | grep "^$1=" | head -1 | cut -d= -f2-; }
                    sig="$(get sig)"; status="$(get status)"; ts="$(get ts)"
                    root="$(get root)"; free="$(get free)"; detail="$(get detail)"
                    echo "[host-storage] sig=$sig status=$status ts=$ts root=$root free=$free%"
                    [ "$sig" = "1" ] || { echo "✗ sig=$sig != 1（信号格式不符/旧版）"; echo "HOST_FAIL bad-sig" > "$D"; rc=1; }
                    [ "$status" = "PASS" ] || { echo "✗ status=$status != PASS"; echo "  详情: $detail"; echo "HOST_FAIL status=$status" > "$D"; rc=1; }
                    [ -n "$ts" ] || { echo "✗ ts 缺失"; echo "HOST_FAIL no-ts" > "$D"; rc=1; }

                    # ts 新鲜度 ≤30min（agent 有 GNU date -d）。m3.0.9 T4：陈旧不再 FAILURE，改 WARN 提示。
                    if [ -n "$ts" ]; then
                      tets=$(date -d "${ts%Z}+00:00" +%s 2>/dev/null || echo 0)
                      now=$(date -u +%s)
                      if [ "$tets" -le 0 ]; then
                        echo "✗ ts 不可解析: $ts"; echo "HOST_FAIL bad-ts" > "$D"; rc=1
                      else
                        age=$(( (now - tets) / 60 ))
                        echo "[host-storage] 信号年龄 ${age}min（阈值 ≤30min）"
                        if [ "$age" -gt 30 ]; then
                          stale=$age
                          echo "⚠ 宿主底盘信号陈旧（${age}min），未走 pre-hook；请用 make selfcheck / verify-all 触发后复跑"
                        fi
                      fi
                    fi

                    if [ "$rc" -ne 0 ]; then
                      echo "✗ 宿主底盘检查失败——详情: $detail"
                      exit "$rc"
                    fi
                    if [ "$stale" -gt 0 ]; then
                      # Job 自身 SUCCESS；selfcheck 读 description 的 HOST_STALE 标记把该行降级为 WARN。
                      printf 'HOST_STALE(%smin) 未走 pre-hook；请用 make selfcheck / verify-all 触发后复跑' "$stale" > "$D"
                      exit 0
                    fi
                    echo "✓ 宿主底盘检查通过（root=$root 空闲=$free% tailscale=online funnel=443/8443/10000）"
                    printf 'HOST_OK root=%s free=%s%% tailscale=online funnel=443/8443/10000' "$root" "$free" > "$D"
                    exit 0
                '''
                script {
                    if (fileExists('/tmp/host_desc.txt')) {
                        currentBuild.description = readFile('/tmp/host_desc.txt').trim()
                    }
                }
            }
        }
    }
    post { always { cleanWs() } }
}
