# test-env.sh : test-rpm.sh 가 읽는 ossutil2 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=ossutil               # RPM 패키지 이름
VER_MACRO=oss_ver         # 버전을 지정하는 spec 매크로 (--define "oss_ver X")
REPO_NAME="ossutil 2"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 체크섬을 기록한 버전이 하나뿐일 때도 검사 (업데이트 단계는 생략)
MIN_VERSIONS=1

case "$ARCH" in
  x86_64)  _goarch=amd64 ;;
  aarch64) _goarch=arm64 ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://gosspublic.alicdn.com/ossutil/v2/$1/ossutil-$1-linux-$_goarch.zip"; }

# 버전 목록 = ossutil-SHA256SUMS 에 공식 문서 체크섬을 기록한 버전 (낮은 → 높은)
#   공식 최신 버전(https://gosspublic.alicdn.com/ossutil/v2/version.txt)이 여기에 없으면 자동 배포되지 않으므로,
#   새 버전은 설치 문서의 SHA256 을 확인해 이 파일에 추가한다.
list_versions() {
  sed -n "s/^[0-9a-f]\{64\}  ossutil-\([0-9.]*\)-linux-$_goarch\.zip$/\1/p" "$(dirname "$SPEC")/ossutil-SHA256SUMS" \
    | grep "^$VER_PREFIX\." | sort -uV
}
