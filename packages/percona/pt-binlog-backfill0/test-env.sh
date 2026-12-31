# test-env.sh : test-rpm.sh 가 읽는 pt-binlog-backfill0 검사 설정 (호스트에서 source)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH, BASE_DIR

PKG=pt-binlog-backfill    # RPM 패키지 이름
VER_MACRO=ptbb_ver        # 버전을 지정하는 spec 매크로 (--define "ptbb_ver X")
REPO_NAME="pt-binlog-backfill 0"
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
# 릴리스가 하나뿐일 때도 검사 (이전 = 새 버전, 업데이트 단계는 생략)
MIN_VERSIONS=1

case "$ARCH" in
  x86_64)  _goarch=amd64 ;;
  aarch64) _goarch=arm64 ;;
esac
# spec 의 Source0 과 같아야 함
version_url() { echo "https://github.com/Percona-Lab/pt-binlog-backfill/releases/download/v$1/pt-binlog-backfill-$1-linux-$_goarch.tar.gz"; }

# 릴리스 태그 vX.Y.Z (정식 버전만, 메이저 VER_PREFIX, 낮은 → 높은 순서)
#   GitHub API 는 비인증 호출 횟수 제한이 있어 쓰지 않는다: git 이 있으면 ls-remote, 없으면 릴리스 atom 피드
list_versions() {
  { if command -v git >/dev/null 2>&1; then
      git ls-remote --tags --refs https://github.com/Percona-Lab/pt-binlog-backfill 2>/dev/null
    else
      curl -sf --max-time 60 https://github.com/Percona-Lab/pt-binlog-backfill/releases.atom
    fi; } \
    | grep -oE '(refs/tags|releases/tag)/v[0-9]+\.[0-9]+\.[0-9]+\b' \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+$' \
    | grep "^$VER_PREFIX\." | sort -uV
}

# ---------- 검사용 MySQL: 사내 mysql 패키지 (로컬 저장소 dist/<OS>/mysql84) ----------
# 검사 컨테이너에 mysql 을 설치해 원본(binlog 켬)과 대상(같은 바이너리로 띄운 두 번째 인스턴스)을 만든다.
# 자동 배포(auto/release.sh)는 TEST_REPOS 의 최신 RPM 을 S3 에서 받아 TEST_REPOS_DIR 로 알려 줌
# 다른 곳의 저장소를 쓰려면 PTBB_MYSQL_REPO=<mysql RPM 이 있는 폴더>
TEST_REPOS="mysql84"
MYSQL_REPO="${PTBB_MYSQL_REPO:-${TEST_REPOS_DIR:-$BASE_DIR/dist/$TARGET_OS}/$TEST_REPOS}"
test_setup() {
  if ! ls "$MYSQL_REPO"/mysql-[0-9]*.rpm >/dev/null 2>&1; then
    echo "    검사용 mysql RPM 이 없습니다: $MYSQL_REPO" >&2
    echo "    → mysql84 를 먼저 빌드하거나 PTBB_MYSQL_REPO 로 지정" >&2
    return 1
  fi
  echo "    검사용 mysql 저장소: $MYSQL_REPO"
  TEST_RUN_ARGS+=(-v "$MYSQL_REPO":/mysqlrepo:ro,z)
}
