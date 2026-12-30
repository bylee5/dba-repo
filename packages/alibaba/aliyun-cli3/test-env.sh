# test-env.sh : test-rpm.sh 가 읽는 aliyun-cli3 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=aliyun-cli            # RPM 패키지 이름
VER_MACRO=acli_ver        # 버전을 지정하는 spec 매크로 (--define "acli_ver X")
REPO_NAME="Alibaba Cloud CLI 3"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 새 버전이 거의 매일 나오므로 S3 최신 RPM 을 올린 지 30일이 지나야 새 버전을 배포 (auto/check-updates.sh)
MIN_INTERVAL_DAYS=30

case "$ARCH" in
  x86_64)  _goarch=amd64 ;;
  aarch64) _goarch=arm64 ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://github.com/aliyun/aliyun-cli/releases/download/v$1/aliyun-cli-linux-$1-$_goarch.tgz"; }

# 릴리스 태그 vX.Y.Z (낮은 → 높은). GitHub API 대신 git ls-remote, 없으면 릴리스 atom 피드
list_versions() {
  { if command -v git >/dev/null 2>&1; then
      git ls-remote --tags --refs https://github.com/aliyun/aliyun-cli 2>/dev/null
    else
      curl -sf --max-time 60 https://github.com/aliyun/aliyun-cli/releases.atom
    fi; } \
    | grep -oE '(refs/tags|releases/tag)/v[0-9]+\.[0-9]+\.[0-9]+\b' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+$' \
    | grep "^$VER_PREFIX\." | sort -uV
}
