# test-inner.sh : ossutil 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG
#
# - 알리바바로는 요청을 보내지 않는다: 가짜 AccessKey 로 로컬 설정, 닫힌 로컬 포트로의 요청만 확인
# - 체크섬을 기록한 버전이 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

P=/opt/ossutil
export HOME=/root

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -4"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "/usr/local/bin/ossutil → $P/bin/ossutil" "[ \"\$(readlink -f /usr/local/bin/ossutil)\" = $P/bin/ossutil ]"
check "PATH 에서 실행됨"                   "command -v ossutil | grep -qx /usr/local/bin/ossutil"
check "ossutil version = $OLD_VER"         "ossutil version 2>&1 | head -1 | grep -qx '$OLD_VER'"
check "필요한 패키지 없음 (정적 실행 파일)" "! rpm -q --requires $PKG | grep -Ev '^rpmlib' | grep -q ."
check "파일이 패키지와 동일 (rpm -V)"      "[ -z \"\$(rpm -V $PKG)\" ]"

# ---------- 7) 실행 (알리바바로 요청 안 함) ----------
run_checks() {  # run_checks <버전>
  log "7) 실행 확인 ($1)"
  printf '[default]\naccessKeyID = LTAIpkgtest\naccessKeySecret = pkgtestsecret\nregion = cn-hangzhou\n' > /root/.ossutilconfig
  check "설정 파일 읽기 (ossutil config get)" "ossutil config get region 2>&1 | grep -qx cn-hangzhou"
  check "명령 도움말 (ossutil cp --help)"     "ossutil cp --help >/tmp/cp-help.out 2>&1; grep -q 'Copy the source' /tmp/cp-help.out"
  check "요청 경로 동작 (닫힌 로컬 포트 → 연결 오류)" \
    "! ossutil ls oss://pkgtest-bucket -e http://127.0.0.1:9 --retry-times 0 >/tmp/req.out 2>&1 && grep -q 'connection refused' /tmp/req.out"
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
  check "ossutil version = $NEW_VER"       "ossutil version 2>&1 | head -1 | grep -qx '$NEW_VER'"
  run_checks "$NEW_VER"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG 2>&1 | tail -4"
check "패키지 삭제됨"                      "! rpm -q $PKG"
check "$P 삭제됨"                          "[ ! -e $P ]"
check "명령어 링크 삭제됨"                 "[ ! -e /usr/local/bin/ossutil ] && [ ! -L /usr/local/bin/ossutil ]"
check "사용자 설정은 남음 (~/.ossutilconfig)" "grep -q LTAIpkgtest /root/.ossutilconfig"
