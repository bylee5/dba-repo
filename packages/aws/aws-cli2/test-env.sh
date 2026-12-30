# test-env.sh : test-rpm.sh 가 읽는 aws-cli2 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH

PKG=aws-cli-v2            # RPM 패키지 이름 (aws-cli 는 AL2023 awscli-2 가 Obsoletes)
VER_MACRO=cli_ver         # 버전을 지정하는 spec 매크로 (--define "cli_ver X")
REPO_NAME="AWS CLI 2"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 새 버전이 거의 매일 나오므로 S3 최신 RPM 을 올린 지 30일이 지나야 새 버전을 배포 (auto/check-updates.sh)
MIN_INTERVAL_DAYS=30

# spec 의 Source0 과 같아야 함
version_url() { echo "https://awscli.amazonaws.com/awscli-exe-linux-$ARCH-$1.zip"; }

# 릴리스 태그 2.X.Y (낮은 → 높은 순)
#   GitHub API 는 비인증 호출 횟수 제한이 있어 쓰지 않는다: git 이 있으면 ls-remote, 없으면 태그 atom 피드
list_versions() {
  { if command -v git >/dev/null 2>&1; then
      git ls-remote --tags --refs https://github.com/aws/aws-cli 2>/dev/null
    else
      curl -sf --max-time 60 https://github.com/aws/aws-cli/tags.atom
    fi; } \
    | grep -oE '(refs/tags|releases/tag)/[0-9]+\.[0-9]+\.[0-9]+\b' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+$' \
    | grep "^$VER_PREFIX\." | sort -uV
}
