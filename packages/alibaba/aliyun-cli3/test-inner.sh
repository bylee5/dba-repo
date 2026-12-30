# test-inner.sh : aliyun-cli 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG
#
# - 알리바바로는 요청을 보내지 않는다: 가짜 AccessKey 로 로컬 설정, 내장 API 목록, 닫힌 로컬 포트로의 요청만 확인
# - 출력이 긴 명령은 파일로 받은 뒤 검사 (pipefail 에서 grep -q 가 먼저 끝나면 SIGPIPE 로 실패 처리됨)
# - alinux4 OS 저장소에도 aliyun-cli(Epoch 0)가 있어, 사내 패키지(Epoch 2)가 우선인지 확인

P=/opt/aliyun-cli
export HOME=/root

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -4"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "/usr/local/bin/aliyun → $P/bin/aliyun" "[ \"\$(readlink -f /usr/local/bin/aliyun)\" = $P/bin/aliyun ]"
check "PATH 에서 실행됨"                   "command -v aliyun | grep -qx /usr/local/bin/aliyun"
check "aliyun version = $OLD_VER"          "aliyun version | head -1 | grep -qx '$OLD_VER'"
check "필요한 패키지 없음 (정적 실행 파일)" "! rpm -q --requires $PKG | grep -Ev '^rpmlib' | grep -q ."
check "파일이 패키지와 동일 (rpm -V)"      "[ -z \"\$(rpm -V $PKG)\" ]"
if dnf -q repoquery --disablerepo="$REPO_ID" aliyun-cli 2>/dev/null | grep -q .; then
  check "OS 저장소의 aliyun-cli 보다 사내 패키지가 우선 (Epoch)" \
    "dnf -q repoquery --latest-limit 1 --qf '%{epoch}:%{version}' aliyun-cli 2>/dev/null | grep -qx '2:$NEW_VER'"
fi

# ---------- 7) 실행 (알리바바로 요청 안 함) ----------
run_checks() {  # run_checks <버전>
  log "7) 실행 확인 ($1)"
  check "설정 저장·읽기 (aliyun configure, 가짜 AccessKey)" \
    "aliyun configure set --profile pkgtest --mode AK --access-key-id LTAIpkgtest --access-key-secret pkgtestsecret --region cn-hangzhou >/dev/null \
     && aliyun configure get --profile pkgtest region | grep -qx cn-hangzhou"
  check "내장 API 목록 (aliyun ecs --help)" "aliyun ecs --help >/tmp/ecs-help.out 2>&1; grep -q DescribeInstances /tmp/ecs-help.out"
  check "요청 경로 동작 (닫힌 로컬 포트 → 연결 오류)" \
    "! aliyun ecs DescribeRegions --profile pkgtest --endpoint 127.0.0.1:9 >/tmp/req.out 2>&1 && grep -q 'connection refused' /tmp/req.out"
}
run_checks "$OLD_VER"

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ] && [ "${OLD_REL:-$REL}" = "$REL" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update $PKG"
  run "yum check-update $PKG; [ \$? -eq 100 ]"
  run "yum update -y --best $PKG 2>&1 | tail -4"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
  check "aliyun version = $NEW_VER"        "aliyun version | head -1 | grep -qx '$NEW_VER'"
  check "사용자 설정 보존 (~/.aliyun/config.json)" "aliyun configure get --profile pkgtest region | grep -qx cn-hangzhou"
  run_checks "$NEW_VER"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG 2>&1 | tail -4"
check "패키지 삭제됨"                      "! rpm -q $PKG"
check "$P 삭제됨"                          "[ ! -e $P ]"
check "명령어 링크 삭제됨"                 "[ ! -e /usr/local/bin/aliyun ] && [ ! -L /usr/local/bin/aliyun ]"
check "사용자 설정은 남음"                 "grep -q pkgtest /root/.aliyun/config.json"
