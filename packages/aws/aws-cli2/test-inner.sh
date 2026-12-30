# test-inner.sh : aws-cli-v2 설치 → 실행 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log / OLD_VER, NEW_VER, REPO_ID, REL, PKG
#
# - AWS 로는 요청을 보내지 않는다: 자격 증명 없이 로컬 설정, 입력 골격 생성, 닫힌 로컬 포트로의 요청만 확인
# - AL2023 이면 OS 기본 awscli-2(/usr/bin/aws)를 함께 설치해 충돌 없이 /usr/local/bin/aws 가 쓰이는지 확인

P=/opt/aws-cli
export HOME=/root

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*' 2>&1 | tail -4"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "/usr/local/bin/aws → $P/dist/aws"   "[ \"\$(readlink -f /usr/local/bin/aws)\" = $P/dist/aws ]"
check "/usr/local/bin/aws_completer → $P/dist/aws_completer" \
  "[ \"\$(readlink -f /usr/local/bin/aws_completer)\" = $P/dist/aws_completer ]"
check "aws --version = $OLD_VER"           "aws --version 2>&1 | grep -q '^aws-cli/$OLD_VER '"
check "파일이 패키지와 동일 (rpm -V)"      "[ -z \"\$(rpm -V $PKG)\" ]"
check "필요한 패키지는 glibc 뿐 (내장 Python)" "! rpm -q --requires $PKG | grep -Ev '^(rpmlib|glibc)' | grep -q ."
check "내장 라이브러리를 Provides 로 노출 안 함" "! rpm -q --provides $PKG | grep -q '\.so'"
check "내장 라이브러리 누락 없음 (ldd)"    "! ldd $P/dist/aws 2>&1 | grep -q 'not found'"

# ---------- 7) 실행 (AWS 로 요청 안 함) ----------
run_checks() {  # run_checks <버전>
  log "7) 실행 확인 ($1)"
  check "설정 저장·읽기 (aws configure)" \
    "aws configure set region ap-northeast-2 --profile pkgtest && aws configure get region --profile pkgtest | grep -qx ap-northeast-2"
  check "입력 골격 생성 (botocore 서비스 모델)" \
    "aws ec2 run-instances --generate-cli-skeleton input >/tmp/skel.json && grep -q '\"ImageId\"' /tmp/skel.json"
  check "요청 경로 동작 (닫힌 로컬 포트 → 연결 오류)" \
    "! aws s3 ls --no-sign-request --endpoint-url http://127.0.0.1:9 --region ap-northeast-2 >/tmp/req.out 2>&1 && grep -q 'Could not connect to the endpoint URL' /tmp/req.out"
  check "자동완성 (aws_completer: s3 l → ls)" \
    "COMP_LINE='aws s3 l' COMP_POINT=8 aws_completer | grep -qx ls"
  check "bash 자동완성 등록 (profile.d, 대화형 셸)" \
    "bash -ic '. /etc/profile.d/aws-cli-completion.sh; complete -p aws' 2>/dev/null | grep -q aws_completer"
}
run_checks "$OLD_VER"

# AL2023: OS 기본 awscli-2 와 함께 설치 (파일 충돌 없음, PATH 에서 사내 패키지 우선)
if [ "$(. /etc/os-release; echo "$ID")" = amzn ] && dnf -q list --available awscli-2 >/dev/null 2>&1; then
  log "7-1) AL2023 기본 awscli-2 와 함께 설치"
  run "dnf -y -q install awscli-2 >/dev/null"
  check "awscli-2 설치됨 (/usr/bin/aws)"   "rpm -q awscli-2 && [ -x /usr/bin/aws ]"
  check "awscli-2 가 사내 패키지를 지우지 않음 (Obsoletes 대상 이름 아님)" "rpm -q $PKG"
  check "aws 명령은 /usr/local/bin/aws"    "command -v aws | grep -qx /usr/local/bin/aws"
  check "aws --version = $OLD_VER"         "aws --version 2>&1 | grep -q '^aws-cli/$OLD_VER '"
  check "OS 저장소만으로 update 해도 사내 패키지 그대로" "dnf -y -q update --disablerepo='$REPO_ID' >/dev/null 2>&1; rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER' && rpm -q awscli-2"
  run "dnf -y -q remove awscli-2 >/dev/null"
  check "awscli-2 를 지워도 사내 aws 는 그대로" "aws --version 2>&1 | grep -q '^aws-cli/$OLD_VER '"
fi

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ] && [ "${OLD_REL:-$REL}" = "$REL" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update $PKG"
  run "yum check-update $PKG; [ \$? -eq 100 ]"
  run "yum update -y --best $PKG 2>&1 | tail -4"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
  check "aws --version = $NEW_VER"         "aws --version 2>&1 | grep -q '^aws-cli/$NEW_VER '"
  check "이전 버전 파일이 남지 않음 (rpm -V)" "[ -z \"\$(rpm -V $PKG)\" ]"
  check "사용자 설정 보존 (~/.aws/config)" "aws configure get region --profile pkgtest | grep -qx ap-northeast-2"
  run_checks "$NEW_VER"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG 2>&1 | tail -4"
check "패키지 삭제됨"                      "! rpm -q $PKG"
check "$P 삭제됨"                          "[ ! -e $P ]"
check "명령어 링크 삭제됨"                 "[ ! -e /usr/local/bin/aws ] && [ ! -L /usr/local/bin/aws ] && [ ! -L /usr/local/bin/aws_completer ]"
check "자동완성 스크립트 삭제됨"           "[ ! -e /etc/profile.d/aws-cli-completion.sh ]"
check "사용자 설정은 남음 (~/.aws/config)" "grep -q pkgtest /root/.aws/config"
