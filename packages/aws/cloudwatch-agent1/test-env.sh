# test-env.sh : test-rpm.sh 가 읽는 cloudwatch-agent1 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=amazon-cloudwatch-agent   # RPM 패키지 이름
VER_MACRO=cw_ver              # 버전을 지정하는 spec 매크로 (--define "cw_ver X")
REPO_NAME="Amazon CloudWatch Agent"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 공개된 버전은 최신 하나뿐 (과거 버전의 빌드 번호를 알 수 없음): 그 버전만 검사, 업데이트 단계는 생략
MIN_VERSIONS=1

case "$ARCH" in
  x86_64)  _cw_arch=amd64 ;;
  aarch64) _cw_arch=arm64 ;;
esac
_cw_base=https://amazoncloudwatch-agent.s3.amazonaws.com
# RPM 버전 1.300075.0.2061 ↔ 공식 버전 1.300075.0b2061 (spec 의 vendor_ver 와 같은 변환)
# spec 의 Source0 과 같아야 함
version_url() { echo "$_cw_base/redhat/$_cw_arch/$(echo "$1" | sed 's/\.\([0-9]*\)$/b\1/')/amazon-cloudwatch-agent.rpm"; }

# 최신 버전 하나 (공식 1.300075.0b2061 → 1.300075.0.2061). 버킷 목록 조회는 막혀 있어 과거 버전은 나열할 수 없다.
list_versions() {
  curl -sf --max-time 60 "$_cw_base/info/latest/CWAGENT_VERSION" | tr -d '[:space:]' \
    | grep -E "^$VER_PREFIX\.[0-9]+\.[0-9]+b[0-9]+$" | sed 's/b\([0-9]*\)$/.\1/' || true
}
