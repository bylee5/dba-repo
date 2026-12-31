# test-env.sh : test-rpm.sh 가 읽는 Percona XtraBackup 공통 검사 설정 (xtrabackup84, xtrabackup97)
#   사용 가능한 변수: SPEC, TARGET_OS, ARCH, BASE_DIR

PKG=percona-xtrabackup    # RPM 패키지 이름
VER_MACRO=xb_ver          # 버전을 지정하는 spec 매크로 (--define "xb_ver 8.4.0.8")
VER_PREFIX="$(sed -n 's/^%global[[:space:]]\{1,\}major[[:space:]]\{1,\}//p' "$SPEC" | head -1)"
REPO_NAME="Percona XtraBackup $VER_PREFIX"
_glibc="$(sed -n 's/^%global[[:space:]]\{1,\}glibc[[:space:]]\{1,\}//p' "$SPEC" | head -1)"

# RPM 버전 X.Y.Z.N ↔ Percona 버전 X.Y.Z-N
_xb_dash() { echo "${1%.*}-${1##*.}"; }
# spec 의 Source0 과 같아야 함
version_url() {
  local d; d="$(_xb_dash "$1")"
  echo "https://downloads.percona.com/downloads/Percona-XtraBackup-$VER_PREFIX/Percona-XtraBackup-$d/binary/tarball/percona-xtrabackup-$d-Linux-x86_64.glibc$_glibc-minimal.tar.gz"
}

# Percona 다운로드 폴더 목록은 읽을 수 없으므로 GitHub 태그 percona-xtrabackup-X.Y.Z-N 사용
#   정식 버전만(-rc 등 제외), 메이저 VER_PREFIX, RPM 버전(X.Y.Z.N)으로 바꿔 낮은 → 높은 순서
#   GitHub API 는 비인증 호출 횟수 제한이 있어 쓰지 않는다: git 이 있으면 ls-remote, 없으면 태그 atom 피드
list_versions() {
  { if command -v git >/dev/null 2>&1; then
      git ls-remote --tags --refs https://github.com/percona/percona-xtrabackup 2>/dev/null
    else
      curl -sf --max-time 60 https://github.com/percona/percona-xtrabackup/tags.atom
    fi; } \
    | grep -oE "percona-xtrabackup-${VER_PREFIX//./\\.}\.[0-9]+-[0-9]+\b" \
    | grep -E -- '-[0-9]+$' \
    | sed -E 's/^percona-xtrabackup-//; s/-([0-9]+)$/.\1/' | sort -uV
}

# ---------- 검사용 MySQL: 같은 메이저의 사내 mysql 패키지 (로컬 저장소 dist/<OS>/mysql<메이저>) ----------
# 검사 컨테이너에 mysql 을 설치·기동해 실제 서버 구성(/etc/mysql/my.cnf, /data/mysql)으로 백업·복원한다.
# 자동 배포(auto/release.sh)는 TEST_REPOS 의 최신 RPM 을 S3 에서 받아 TEST_REPOS_DIR 로 알려 줌
# 다른 곳의 저장소를 쓰려면 XB_MYSQL_REPO=<mysql RPM 이 있는 폴더>
TEST_REPOS="mysql${VER_PREFIX//./}"
MYSQL_REPO="${XB_MYSQL_REPO:-${TEST_REPOS_DIR:-$BASE_DIR/dist/$TARGET_OS}/$TEST_REPOS}"
test_setup() {
  if ! ls "$MYSQL_REPO"/mysql-[0-9]*.rpm >/dev/null 2>&1; then
    echo "    검사용 mysql RPM 이 없습니다: $MYSQL_REPO" >&2
    echo "    → mysql${VER_PREFIX//./} 을 먼저 빌드하거나 XB_MYSQL_REPO 로 지정" >&2
    return 1
  fi
  echo "    검사용 mysql 저장소: $MYSQL_REPO"
  TEST_RUN_ARGS+=(-v "$MYSQL_REPO":/mysqlrepo:ro,z)
}
