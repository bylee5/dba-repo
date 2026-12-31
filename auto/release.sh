#!/usr/bin/env bash
# =============================================================================
# auto/release.sh : 새 버전(또는 같은 버전의 새 Release) 하나를 빌드 → 검사 → 서명 → S3 업로드
#
# 사용법: auto/release.sh <저장소 ID> <버전> [Release]
#   새 버전         : auto/release.sh mysql84 8.4.14        (Release 1)
#   같은 버전 재빌드: auto/release.sh mysql84 8.4.13.1 5    (함께 빌드하는 구성 요소가 새로 나왔을 때,
#                                                          Release 는 S3 최신보다 커야 함)
#
#   1) S3 의 최신 RPM(이전 버전·Release)을 검사 저장소로 받음
#      검사에 다른 사내 패키지가 필요하면(test-env.sh 의 TEST_REPOS, 예: xtrabackup84 → mysql84) 그 최신 RPM 도 받음
#   2) test-rpm.sh: 새 RPM 을 빌드하고 (구성 요소는 test-env.sh 의 build_defines 로 최신 릴리스),
#      이전 RPM 설치 → 새 RPM 업데이트까지 검사 (OLD_REL = S3 에 있는 이전 RPM 의 Release)
#   3) 검사 통과 시에만 publish-s3.sh push 로 서명·업로드
# 종료 코드 0 = 배포 완료. 실패하면 S3 는 바뀌지 않음.
# =============================================================================
set -euo pipefail
. "$(dirname "$0")/lib.sh"

[ $# -eq 2 ] || [ $# -eq 3 ] || die "사용법: $0 <저장소 ID> <버전> [Release]"
REPO="$1"; NEW="$2"; NEW_REL="${3:-1}"
load_pkg_env "$REPO"

cur="$(latest_in_s3 "$REPO" "$PKG")"
[ -n "$cur" ] || die "S3 에 $REPO 의 기존 RPM 이 없습니다 → 처음은 publish-s3.sh bootstrap 으로 수동 업로드"
read -r OLD OLD_REL <<<"$cur"
if s3_list "$REPO" | rpm_versions "$PKG" | grep -qxF "$NEW $NEW_REL"; then
  die "$PKG $NEW-$NEW_REL 은 이미 S3 에 있습니다"
fi
if [ "$NEW" = "$OLD" ] && [ "$NEW_REL" -le "$OLD_REL" ]; then
  die "같은 버전을 다시 빌드할 때는 Release 가 S3 최신($OLD-$OLD_REL)보다 커야 합니다: $NEW_REL"
fi

TEST_REPO="$STATE_DIR/test/$REPO"
rm -rf "$TEST_REPO"; mkdir -p "$TEST_REPO"
log "이전 RPM 받기: $PKG $OLD-$OLD_REL"
aws s3 cp "$S3_YUM/$REPO/" "$TEST_REPO/" --recursive --only-show-errors \
  --exclude '*' --include "$PKG-$OLD-$OLD_REL.*.rpm"
ls "$TEST_REPO/$PKG-$OLD-$OLD_REL".*.rpm >/dev/null 2>&1 || die "이전 RPM 을 받지 못했습니다"

# 검사용 다른 저장소: 최신 RPM 하나씩 $STATE_DIR/test-repos/<os>/<저장소 ID>/ 에 받음 (바뀌지 않았으면 다시 받지 않음)
fetch_test_repo() {  # fetch_test_repo <저장소 ID>
  local repo="$1" dir="$TEST_REPOS_DIR/$1" d pkg cur v r f
  d="$(pkg_dir "$repo")" || die "검사용 저장소의 spec 없음: $repo"
  pkg="$(sed -n 's/^Name:[[:space:]]*//p' "$d/$repo.spec" | head -1)"
  cur="$(latest_in_s3 "$repo" "$pkg")"
  [ -n "$cur" ] || die "검사용 $repo RPM 이 S3 에 없습니다 → publish-s3.sh bootstrap $repo 먼저"
  read -r v r <<<"$cur"
  f="$(s3_list "$repo" | grep -F "$pkg-$v-$r." | grep -F ".$ARCH.rpm" | head -1)"
  [ -n "$f" ] || die "검사용 $pkg $v-$r 의 $ARCH RPM 이 S3 에 없습니다"
  mkdir -p "$dir"
  if [ -f "$dir/$f" ]; then
    log "검사용 RPM: $f (이미 받음)"
  else
    log "검사용 RPM 받기: $f"
    # 다 받은 뒤에 이름을 바꿈: 중간에 끊긴 파일을 다음에 쓰지 않도록
    aws s3 cp "$S3_YUM/$repo/$f" "$dir/$f.part" --only-show-errors || die "검사용 RPM 을 받지 못했습니다: $f"
    mv "$dir/$f.part" "$dir/$f"
  fi
  find "$dir" -maxdepth 1 -type f ! -name "$f" -delete     # 옛 버전 (0.6GB 안팎)
}
if [ -n "${TEST_REPOS:-}" ]; then
  export TEST_REPOS_DIR="$STATE_DIR/test-repos/$TARGET_OS"
  for r in $TEST_REPOS; do fetch_test_repo "$r"; done
fi

if declare -F build_defines >/dev/null; then
  comp="$(build_defines 2>/dev/null | tr '\n' ' ')"
  [ -n "$comp" ] && log "구성 요소: $comp"     # run-daily.sh 가 Slack 알림에 붙임
fi

log "빌드·검사: $PKG $OLD-$OLD_REL → $NEW-$NEW_REL"
cd "$ROOT_DIR"
OUT_DIR="$TEST_REPO" REL="$NEW_REL" OLD_REL="$OLD_REL" TARGET_OS="$TARGET_OS" BUILD_MODE=container \
  bash "$ROOT_DIR/test-rpm.sh" "$REPO" "$OLD" "$NEW"

shopt -s nullglob; rpms=("$TEST_REPO/$PKG-$NEW-$NEW_REL".*.rpm); shopt -u nullglob
[ "${#rpms[@]}" -gt 0 ] || die "빌드된 RPM 이 없습니다: $TEST_REPO/$PKG-$NEW-$NEW_REL.*.rpm"

log "배포: ${rpms[*]##*/}"
bash "$AUTO_DIR/publish-s3.sh" push "$REPO" "${rpms[@]}"
rm -rf "$TEST_REPO"
log "완료: $REPO $PKG $NEW-$NEW_REL"
