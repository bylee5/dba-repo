# test-inner.sh : amazon-cloudwatch-agent 설치 → 설정 변환·실행 → (업데이트) → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG
#
# - 공식 설치 스크립트의 amazon-cloudwatch-agent-ctl 은 systemd 가 실제로 돌고 있어야 동작한다
#   ("unknown init system" 이면 %preun 이 실패해 삭제가 안 됨). 컨테이너에는 systemd 가 돌지 않으므로
#   ctl 과 같은 방법으로 확인해 안 돌면 (일회용 컨테이너의) systemctl 을 명령 기록용 가짜로 바꾼다 (운영 서버는 진짜 systemd).
# - ctl 의 fetch-config 대신 같은 단계(config-translator → -schematest)를 직접 실행하고,
#   에이전트는 cwagent 계정으로 직접 띄운다. AWS 자격 증명이 없으므로 CloudWatch 로 아무것도 보내지 않는다.
# - 공개된 버전이 최신 하나뿐이라 OLD_VER = NEW_VER 이면 업데이트 단계(8)는 재설치 검사로 대신한다.

C=/opt/aws/amazon-cloudwatch-agent
B=$C/bin
E=$C/etc
VENDOR_VER() { echo "$1" | sed 's/\.\([0-9]*\)$/b\1/'; }   # RPM 1.300075.0.2061 → 공식 1.300075.0b2061
AGENT_PID=""

start_agent() {
  : > $C/logs/amazon-cloudwatch-agent.log 2>/dev/null || true
  chown -R cwagent:cwagent $C/logs $C/var
  runuser -u cwagent -- $B/amazon-cloudwatch-agent -config $E/amazon-cloudwatch-agent.toml \
    -envconfig $E/env-config.json -otelconfig $E/amazon-cloudwatch-agent.yaml \
    -pidfile $C/var/amazon-cloudwatch-agent.pid >/tmp/agent.out 2>&1 &
  AGENT_PID=$!
  for _ in $(seq 1 60); do
    grep -q 'Everything is ready' $C/logs/amazon-cloudwatch-agent.log 2>/dev/null && return 0
    kill -0 "$AGENT_PID" 2>/dev/null || break
    sleep 1
  done
  echo "    에이전트 기동 실패:"; tail -20 $C/logs/amazon-cloudwatch-agent.log /tmp/agent.out 2>/dev/null | cut -c1-200 | sed 's/^/      /'
  return 1
}
stop_agent() {
  [ -n "$AGENT_PID" ] || return 0
  pkill -TERM -f "$B/amazon-cloudwatch-agent -config" 2>/dev/null
  wait "$AGENT_PID" 2>/dev/null; AGENT_PID=""
}
# 설정 JSON → TOML 변환과 검증 (ctl -a fetch-config 의 내부 단계와 같음)
translate() {
  $B/config-translator --input $E/amazon-cloudwatch-agent.json --input-dir $E/amazon-cloudwatch-agent.d \
    --output $E/amazon-cloudwatch-agent.toml --mode onPrem --config $E/common-config.toml --multi-config default \
    >/tmp/translate.log 2>&1 \
  && $B/amazon-cloudwatch-agent -schematest -config $E/amazon-cloudwatch-agent.toml >>/tmp/translate.log 2>&1
}
run_checks() {  # run_checks <버전>
  local v="$1"
  log "7) 설정 변환·실행 ($v)"
  cat > $E/amazon-cloudwatch-agent.d/file_pkgtest.json.tmp <<'EOF'
{ "agent": { "metrics_collection_interval": 10, "region": "ap-northeast-2", "run_as_user": "cwagent" },
  "metrics": { "namespace": "PkgTest",
    "metrics_collected": { "mem": { "measurement": ["mem_used_percent"] },
                           "disk": { "measurement": ["used_percent"], "resources": ["/"] } } },
  "logs": { "logs_collected": { "files": { "collect_list": [
    { "file_path": "/tmp/pkgtest-app.log", "log_group_name": "pkgtest" } ] } } } }
EOF
  echo "hello" > /tmp/pkgtest-app.log
  check "설정 변환·검증 (config-translator, -schematest)" "translate || { tail -5 /tmp/translate.log; false; }"
  check "변환 결과에 mem·disk 입력, 리전"  "grep -q 'inputs.mem' $E/amazon-cloudwatch-agent.toml && grep -q 'inputs.disk' $E/amazon-cloudwatch-agent.toml && grep -q 'ap-northeast-2' $E/amazon-cloudwatch-agent.toml"
  check "잘못된 설정은 거부" \
    "mkdir -p /tmp/badcfg && echo '{\"metrics\": {\"metrics_collected\": {\"mem\": {\"measurement\": 5}}}}' > /tmp/badcfg/file_bad.json.tmp \
     && ! $B/config-translator --input /tmp/none.json --input-dir /tmp/badcfg --output /tmp/bad.toml --mode onPrem --config $E/common-config.toml --multi-config default >/dev/null 2>&1"
  if start_agent; then
    check "에이전트 실행 (cwagent 계정, 'Everything is ready')" "pgrep -u cwagent -f '^$B/amazon-cloudwatch-agent -config'"
    check "로그 수집 시작 (/tmp/pkgtest-app.log → pkgtest)"    "grep -q 'piping log from pkgtest' $C/logs/amazon-cloudwatch-agent.log"
    check "로그 파일 경로 링크 (/var/log/amazon/amazon-cloudwatch-agent)" \
      "[ -s /var/log/amazon/amazon-cloudwatch-agent/amazon-cloudwatch-agent.log ]"
    stop_agent
    check "에이전트 종료됨"                "! pgrep -f '$B/amazon-cloudwatch-agent -config'"
  else
    FAIL=$((FAIL+1)); FAILED+=("에이전트 실행 ($v)")
  fi
}

log "검사 준비: runuser·pgrep, systemctl (systemd 가 안 돌면 가짜)"
run "dnf -y -q install util-linux procps-ng >/dev/null"
# ctl 의 init 확인과 같은 조건: systemctl 출력에 -.mount 가 있어야 systemd 로 판단
if [ "$(systemctl 2>/dev/null | grep -c -E '\-\.mount\s')" != 1 ]; then
  [ -e /usr/bin/systemctl ] && mv -f /usr/bin/systemctl /usr/bin/systemctl.orig
  cat > /usr/bin/systemctl <<'EOF'
#!/bin/sh
# 검사용 가짜 systemctl: ctl 의 init 확인(인자 없이 실행 → -.mount 줄)만 통과시키고 호출은 기록
[ $# -eq 0 ] && { echo "-.mount  loaded active mounted Root Mount"; exit 0; }
echo "systemctl $*" >> /tmp/systemctl.log
case "$1" in is-active|is-enabled) exit 3 ;; esac
exit 0
EOF
  chmod 755 /usr/bin/systemctl
  FAKE_SYSTEMCTL=1
fi

# ---------- 6) 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -6"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2 (공식·AL2023 패키지보다 우선)" "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "agent -version = $(VENDOR_VER "$OLD_VER")" "$B/amazon-cloudwatch-agent -version | grep -q '^CWAgent/$(VENDOR_VER "$OLD_VER") '"
check "CWAGENT_VERSION 파일"               "grep -qx '$(VENDOR_VER "$OLD_VER")' $B/CWAGENT_VERSION"
check "amazon-cloudwatch-agent-ctl 이 PATH 에 있음" "command -v amazon-cloudwatch-agent-ctl"
check "파일 권한·내용이 패키지와 동일 (rpm -V)" "[ -z \"\$(rpm -V $PKG)\" ]"
check "common-config.toml 은 설정 파일 (%config)" "rpm -qc $PKG | grep -qx $E/common-config.toml"
check "/usr/lib/.build-id 링크 없음"       "! rpm -ql $PKG | grep -q '^/usr/lib/.build-id'"
check "cwagent 계정 생성됨 (공식 %pre)"    "id cwagent"
check "systemd 유닛 설치됨"                "[ -f /etc/systemd/system/amazon-cloudwatch-agent.service ]"
check "에이전트 설정은 없음 (서버에서 작성)" "[ ! -e $E/amazon-cloudwatch-agent.toml ] && [ -z \"\$(ls -A $E/amazon-cloudwatch-agent.d)\" ]"
check "바이너리 라이브러리 누락 없음 (ldd)" "! ldd $B/amazon-cloudwatch-agent 2>&1 | grep -q 'not found'"

# ---------- 7) 실행 ----------
run_checks "$OLD_VER"

# ---------- 8) 업데이트 (릴리스가 하나뿐이면 재설치) ----------
echo "# test-marker: 운영자가 고친 공통 설정" >> $E/common-config.toml
if [ "$OLD_VER" = "$NEW_VER" ] && [ "${OLD_REL:-$REL}" = "$REL" ]; then
  log "8) 업데이트 대신 재설치: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
  run "yum reinstall -y $PKG 2>&1 | tail -4"
else
  log "8) 업데이트: yum update $PKG"
  run "yum check-update $PKG; [ \$? -eq 100 ]"
  run "yum update -y --best $PKG 2>&1 | tail -6"
fi
check "설치 버전 $NEW_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
check "패키지가 하나만 설치됨"             "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
check "agent -version = $(VENDOR_VER "$NEW_VER")" "$B/amazon-cloudwatch-agent -version | grep -q '^CWAgent/$(VENDOR_VER "$NEW_VER") '"
check "고친 common-config.toml 보존 (noreplace)" "grep -q 'test-marker' $E/common-config.toml"
check "변환한 에이전트 설정 보존"          "[ -f $E/amazon-cloudwatch-agent.toml ]"
[ "${FAKE_SYSTEMCTL:-0}" = 1 ] && \
  check "설치 스크립트가 서비스 상태 확인 (ctl → systemctl)" "grep -q 'amazon-cloudwatch-agent' /tmp/systemctl.log"
run_checks "$NEW_VER"

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG 2>&1 | tail -4"
check "패키지 삭제됨"                      "! rpm -q $PKG"
check "바이너리 삭제됨"                    "[ ! -e $B/amazon-cloudwatch-agent ]"
check "ctl 링크 삭제됨"                    "[ ! -e /usr/bin/amazon-cloudwatch-agent-ctl ] && [ ! -L /usr/bin/amazon-cloudwatch-agent-ctl ]"
check "systemd 유닛 삭제됨"                "[ ! -f /etc/systemd/system/amazon-cloudwatch-agent.service ]"
check "변환한 에이전트 설정은 남음 (패키지 파일 아님)" "[ -f $E/amazon-cloudwatch-agent.toml ]"
