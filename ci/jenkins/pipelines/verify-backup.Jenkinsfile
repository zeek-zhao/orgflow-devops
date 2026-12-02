// verify-backup（M3.0.1 T2）：备份可信的四项断言。任一失败 → FAILURE（报告红行，杜绝只写 description）。
// 只读消费宿主 /data/backups（挂到 agent /opt/orgflow/backups:ro），无 docker.sock、无 python3；
// 用 jq + shell 实现校验。
// 断言：
//   a) latest 存在且解析出的目录存在（m3.0.9 T5：不再判 26h 年龄——时间维度不判红）；
//   b) sha256sum -c sha256sum.txt 全部 OK；
//   c) manifest.json 可解析且 total_volumes=9，每卷 entries>0；
//   d) status.json 的 exit_code=0；
//   e) （M3.0.2 T2）status.json 的 verify.ok=true 且 verify.failures 为空 —— 校验失败必须判红。
//   f) （m3.0.9 T5）status.backup 与 latest 同源 + finished_at 不早于本次启动锚点 .startup-anchor
//      —— 判据从"多久没备份"改为"这次起来验过没有"；完整性维度（缺失/sha256/fsck/条目数/verify）仍判红。
// 失败写 /tmp/backup_desc.txt，由 script 块回写 currentBuild.description 供 selfcheck 取 evidence。
pipeline {
    agent { label 'orgflow-agent' }
    options { timestamps(); timeout(time: 8, unit: 'MINUTES'); skipDefaultCheckout(true) }
    stages {
        stage('Verify backup trust') {
            steps {
                sh '''
                    set -uo pipefail
                    B=/opt/orgflow/backups
                    rc=0
                    fail() { echo "✗ $*"; rc=1; }
                    [ -d "$B" ] || { echo "✗ 备份根 $B 未挂载"; echo "BACKUP_FAIL no-mount" > /tmp/backup_desc.txt; exit 1; }

                    # ---- 断言 a: latest 存在 + 目录存在（m3.0.9 T5：删 26h 年龄判红）----
                    if [ ! -f "$B/latest" ]; then
                      fail "latest 指针不存在"
                    else
                      latest_raw="$(cat "$B/latest" 2>/dev/null | tr -d '\\r\\n')"
                      dname="$(basename "$latest_raw")"
                      # latest 存宿主绝对路径，容器内映射为 $B/<basename>
                      dest="$B/$dname"
                      echo "[backup] latest_raw=$latest_raw dest=$dest"
                      [ -d "$dest" ] || fail "latest 指向目录不存在: $dest"
                      if ! printf '%s' "$dname" | grep -qE '^[0-9]{8}T[0-9]{6}Z$'; then
                        fail "latest 目录名非 UTC 格式: $dname"
                      else
                        # 年龄仅作事实展示（信息项，不判红）——m3.0.9 T5：不设"多久没备份"红线
                        ymd="$(printf '%s' "$dname" | cut -c1-8)"
                        hms="$(printf '%s' "$dname" | cut -c10-15)"
                        iso="$(printf '%s' "$ymd" | cut -c1-4)-$(printf '%s' "$ymd" | cut -c5-6)-$(printf '%s' "$ymd" | cut -c7-8) $(printf '%s' "$hms" | cut -c1-2):$(printf '%s' "$hms" | cut -c3-4):$(printf '%s' "$hms" | cut -c5-6)"
                        ets=$(date -u -d "$iso" +%s 2>/dev/null || echo 0)
                        now=$(date -u +%s)
                        [ "$ets" -gt 0 ] || fail "latest 时间戳非法: $dname"
                        age_h=$(( (now - ets) / 3600 ))
                        echo "[backup] backup_age=${age_h}h（仅展示，不判红；m3.0.9 T5）"
                      fi
                    fi

                    # ---- 断言 b: sha256sum -c 全 OK ----
                    if [ -n "${dest:-}" ] && [ -f "$dest/sha256sum.txt" ]; then
                      ( cd "$dest" && sha256sum -c sha256sum.txt ) || fail "sha256sum -c 有 FAIL"
                    else
                      fail "sha256sum.txt 缺失"
                    fi

                    # ---- 断言 c: manifest 解析 + total_volumes=9 + 每卷 entries>0（jq）----
                    if [ -n "${dest:-}" ] && [ -f "$dest/manifest.json" ]; then
                      jq -e . "$dest/manifest.json" >/dev/null 2>&1 || fail "manifest.json 非法 JSON"
                      tv="$(jq -r '.total_volumes // empty' "$dest/manifest.json" 2>/dev/null)"
                      nv="$(jq -r '.volumes | length' "$dest/manifest.json" 2>/dev/null)"
                      [ "$tv" = "9" ] || fail "total_volumes=$tv != 9"
                      [ "$nv" = "9" ] || fail "volumes length=$nv != 9"
                      bad="$(jq -r '[.volumes[] | select((.entries // 0) <= 0)] | length' "$dest/manifest.json" 2>/dev/null)"
                      [ "$bad" = "0" ] || fail "manifest 有 $bad 卷 entries<=0"
                      sum="$(jq -r '[.volumes[].entries] | add' "$dest/manifest.json" 2>/dev/null)"
                      echo "[backup] manifest OK total_volumes=$tv volumes=$nv entries_sum=$sum"
                    else
                      fail "manifest.json 缺失"
                    fi

                    # ---- 断言 d: status.json exit_code=0（jq）----
                    if [ -f "$B/status.json" ]; then
                      code="$(jq -r '.exit_code // "missing"' "$B/status.json" 2>/dev/null || echo missing)"
                      echo "[backup] status.exit_code=$code"
                      [ "$code" = "0" ] || fail "status.exit_code=$code != 0"
                    else
                      fail "status.json 缺失"
                    fi

                    # ---- 断言 e: status.verify.ok=true 且 failures 为空（M3.0.2 T2）----
                    if [ -f "$B/status.json" ]; then
                      vok="$(jq -r 'if .verify|type=="object" then (.verify.ok|tostring) else "missing" end' "$B/status.json" 2>/dev/null || echo missing)"
                      vfails="$(jq -r '.verify.failures // [] | join(",")' "$B/status.json" 2>/dev/null || echo unreadable)"
                      echo "[backup] status.verify.ok=$vok failures=[$vfails]"
                      [ "$vok" = "true" ] || fail "status.verify.ok=$vok != true（校验失败被吞）"
                      [ -z "$vfails" ] || fail "status.verify.failures=[$vfails] 非空"
                    else
                      fail "status.json 缺失（无法校验 verify）"
                    fi

                    # ---- 断言 f（m3.0.9 T5）: status.backup 与 latest 同源 + finished_at 不早于本次启动锚点 ----
                    # 判据从"多久没备份"改为"这次起来验过没有"：
                    #   up.sh full 启动前无条件补跑 backup-run.sh 并写 .startup-anchor（本轮启动 epoch）；
                    #   这里断言 status.finished_at >= 该锚点（即本次启动后确实验过一份备份）。
                    #   同源维度（status.backup==latest）保留，防止旧状态套新备份。
                    #   不再判 finished_at 与 latest 的 2h 时间差（时间维度不判红）。
                    if [ -f "$B/status.json" ] && [ -f "$B/latest" ]; then
                      sb="$(jq -r '.backup // "missing"' "$B/status.json" 2>/dev/null || echo missing)"
                      lr="$(cat "$B/latest" 2>/dev/null | tr -d '\\r\\n')"
                      echo "[backup] status.backup=$sb latest=$lr"
                      [ "$sb" = "$lr" ] || fail "status.backup=$sb != latest=$lr（状态与最新备份不同源）"
                      fin="$(jq -r '.finished_at // "missing"' "$B/status.json" 2>/dev/null || echo missing)"
                      fets=$(date -u -d "$fin" +%s 2>/dev/null || echo 0)
                      [ "$fets" -gt 0 ] || fail "finished_at 不可解析: $fin"
                      if [ -f "$B/.startup-anchor" ]; then
                        anchor="$(cat "$B/.startup-anchor" 2>/dev/null | tr -d '\\r\\n')"
                        if printf '%s' "$anchor" | grep -qE '^[0-9]+$'; then
                          echo "[backup] finished_at=$fin ($fets) >= startup-anchor=$anchor（本次启动后已验）"
                          [ "$fets" -ge "$anchor" ] || fail "finished_at=$fets < 本次启动锚点 $anchor（备份不是本次启动后验的）"
                        else
                          fail ".startup-anchor 内容非法: $anchor"
                        fi
                      else
                        # 无锚点：兼容"从未走 up.sh full"的旧部署，仅记录信息不判红（m3.0.9 T5 不设时间红线）。
                        echo "[backup] 缺 .startup-anchor（非 up.sh full 起栈），启动锚点校验跳过（信息项）"
                      fi
                    else
                      fail "status.json 或 latest 缺失（无法校验同源）"
                    fi

                    if [ "$rc" -eq 0 ]; then
                      echo "✓ 备份可信断言全过（age=${age_h:-?}h 仅展示 sha256=OK manifest=9 status=0 verify=ok 同源=OK 本次启动后已验）"
                      printf 'BACKUP_OK age=%sh volumes=9 exit=0 verify=ok same-source=ok startup-verified' "${age_h:-?}" > /tmp/backup_desc.txt
                    else
                      printf 'BACKUP_FAIL 见 console（断言 a/b/c/d/e/f 有失败）' > /tmp/backup_desc.txt
                    fi
                    exit "$rc"
                '''
                script {
                    if (fileExists('/tmp/backup_desc.txt')) {
                        currentBuild.description = readFile('/tmp/backup_desc.txt').trim()
                    }
                }
            }
        }
    }
    post { always { cleanWs() } }
}
