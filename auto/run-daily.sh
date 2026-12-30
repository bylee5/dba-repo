#!/usr/bin/env bash
# =============================================================================
# auto/run-daily.sh : 매일 실행 (systemd 타이머 dba-repo-auto.timer)
#
#   1) 보류 확인: /etc/dba-repo/hold 가 있으면 알림만 하고 종료 (hold-<저장소 ID> 는 그 저장소만 제외)
#   2) git pull (GIT_PULL=1)
#   3) OS 마다 (기본 al2023 = targets.conf, 그다음 EXTRA_OS 의 OS = targets-<os>.conf):
#      check-updates.sh 로 새 버전 확인
#   4) MODE=notify  → 결과만 Slack 으로
#      MODE=publish → 새 버전마다 release.sh (빌드·검사·서명·S3 업로드, OSS_OS 면 OSS 사본까지), 결과를 Slack 으로
#                     같은 버전이라도 함께 빌드하는 구성 요소(감사 플러그인)가 새로 나왔으면 Release+1 로 재빌드·배포
#      보관 정책 (publish-s3.sh prune): 기본은 확인만, 정리 대상이 바뀐 날만 알림 (PRUNE_DELETE=1 이면 정리)
#   5) 현황 페이지 갱신 (status-page.sh → <BASE_URL>/status/index.html, 배포 기록은 $STATE_DIR/history.tsv)
#      (현황 페이지는 기본 OS 만. 다른 OS 의 배포 기록은 history-<os>.tsv)
#   한 저장소가 실패해도 나머지는 계속 진행. 로그: $LOG_DIR/<날짜>/
# =============================================================================
set -uo pipefail
. "$(dirname "$0")/lib.sh"

mkdir -p "$LOG_DIR" "$STATE_DIR"
exec 9>"$STATE_DIR/run.lock"
flock -n 9 || die "이미 실행 중입니다 ($STATE_DIR/run.lock)"

DAY_LOG="$LOG_DIR/$(date +%Y%m%d-%H%M)"; mkdir -p "$DAY_LOG"
HOST="$(hostname -s)"

if [ -e "$HOLD_FILE" ]; then
  notify warn "[dba-repo] $HOST 자동 배포 보류 중" "*보류 파일* \`$HOLD_FILE\` (지우면 다음 실행부터 재개)" hold
  bash "$AUTO_DIR/status-page.sh" >"$DAY_LOG/status-page.log" 2>&1 || true   # 보류 표시 (마지막 확인 결과로)
  exit 0
fi

if [ "${GIT_PULL:-1}" = "1" ]; then
  slack_sum="$(cksum < "$AUTO_DIR/slack-alert.py")"
  git -C "$ROOT_DIR" pull -q --ff-only >"$DAY_LOG/git-pull.log" 2>&1 \
    || { notify fail "[dba-repo] $HOST git pull 실패" "오늘 실행 중단 · *로그* \`$DAY_LOG/git-pull.log\`" git_pull; exit 1; }
  # pull 로 바뀐 스크립트를 쓰도록 다시 읽음
  . "$AUTO_DIR/lib.sh"
  # 버튼 서비스는 계속 떠 있으므로 코드가 바뀌었으면 다시 시작 (실행 중일 때만)
  [ "$slack_sum" = "$(cksum < "$AUTO_DIR/slack-alert.py")" ] || systemctl try-restart dba-repo-slack 2>/dev/null || true
fi

# OS 하나 처리: 새 버전 확인 → (publish) 빌드·검사·배포. 기본 OS(al2023)는 targets.conf, check.tsv, history.tsv
#   EXTRA_OS 의 OS 는 targets-<os>.conf, check-<os>.tsv, history-<os>.tsv, 알림 머리말 [dba-repo/<os>]
run_os() {  # run_os <os>   (하위 셸에서 실행: lib.sh 를 그 OS 로 다시 읽음)
  export TARGET_OS="$1"; unset TARGETS_FILE
  . "$AUTO_DIR/lib.sh"
  local sfx="" tag="[dba-repo]" st repo pkg cv cr nv why u nrel lf start result extra hist
  [ "$TARGET_OS" = al2023 ] || { sfx="-$TARGET_OS"; tag="[dba-repo/$TARGET_OS]"; }
  [ -f "$TARGETS_FILE" ] || { log "$TARGET_OS: 대상 목록 없음 ($TARGETS_FILE), 건너뜀"; return 0; }
  hist="$STATE_DIR/history$sfx.tsv"

  log "새 버전 확인: $TARGET_OS (MODE=$MODE)"
  bash "$AUTO_DIR/check-updates.sh" > "$DAY_LOG/check$sfx.tsv" 2> "$DAY_LOG/check$sfx.log"
  local updates=() lines=()
  # updates 항목: "<저장소 ID> <버전> <Release>"  (update = 새 버전 Release 1, rebuild = 같은 버전 Release+1)
  while IFS=$'\t' read -r st repo pkg cv cr nv why; do
    case "$st" in
      update)  if held "$repo"; then lines+=("• $repo: \`$pkg $cv\` → \`$nv\` (보류)")
               else updates+=("$repo $nv 1"); lines+=("• $repo: \`$pkg $cv\` → \`$nv\`"); fi ;;
      rebuild) if held "$repo"; then lines+=("• $repo: \`$pkg $cv-$cr\` → \`$cv-$nv\` 재빌드 ($why) (보류)")
               else updates+=("$repo $cv $nv"); lines+=("• $repo: \`$pkg $cv-$cr\` → \`$cv-$nv\` 재빌드 ($why)"); fi ;;
      wait)    log "$repo: $pkg $cv → $nv 대기 (배포 간격, $why 이후 배포)" ;;   # 매일 알리지 않음
      empty)   lines+=("• $repo: S3 에 없음 (벤더 최신 \`$nv\`) → \`TARGET_OS=$TARGET_OS publish-s3.sh bootstrap\` 필요") ;;
      error)   lines+=("• $repo: 확인 실패 — $nv") ;;
    esac
  done < "$DAY_LOG/check$sfx.tsv"

  if [ "${#lines[@]}" -eq 0 ]; then
    log "새 버전 없음: $TARGET_OS"
    [ "${NOTIFY_NO_UPDATE:-0}" = "1" ] && notify info "$tag $HOST 새 버전 없음" "" no_update "$TARGET_OS"
  else
    notify info "$tag $HOST 새 버전 확인 결과 (MODE=$MODE)" "$(printf '%s\n' "${lines[@]}")" check "$TARGET_OS"
  fi

  [ "$MODE" = publish ] || return 0
  for u in ${updates[@]+"${updates[@]}"}; do
    read -r repo nv nrel <<<"$u"
    lf="$DAY_LOG/$repo$sfx-$nv-$nrel.log"
    start=$(date +%s)
    if bash "$AUTO_DIR/release.sh" "$repo" "$nv" "$nrel" >"$lf" 2>&1; then
      result="$(grep -Eo 'PASS [0-9]+ / FAIL [0-9]+' "$lf" | tail -1)"
      extra="$(grep -Eo '구성 요소: .*' "$lf" | tail -1)"
      # 배포 기록 (현황 페이지): 시각 저장소 버전 Release 결과 검사 분
      printf '%s\t%s\t%s\t%s\tok\t%s\t%s\n' "$(date +%s)" "$repo" "$nv" "$nrel" "$result" "$(( ($(date +%s)-start)/60 ))" >> "$hist"
      notify ok "$tag $HOST $repo $nv-$nrel 배포 성공" "$(time_line 완료 "$start")\n*검사* \`${result:-?}\`${extra:+ · *${extra%%: *}* \`${extra#*: }\`}\nyum 반영: 최대 1시간 (metadata_expire)" deploy_ok "$TARGET_OS/$repo"
    else
      printf '%s\t%s\t%s\t%s\tfail\t%s\t%s\n' "$(date +%s)" "$repo" "$nv" "$nrel" \
        "$(grep -Eo 'PASS [0-9]+ / FAIL [0-9]+' "$lf" | tail -1)" "$(( ($(date +%s)-start)/60 ))" >> "$hist"
      notify fail "$tag $HOST $repo $nv-$nrel 배포 실패" "S3 는 바뀌지 않음\n$(time_line 실패 "$start")\n*로그* \`$lf\`\n\`\`\`$(grep -E '\[FAIL\]|\[오류\]|error|Error' "$lf" | tail -15)\`\`\`" deploy_fail "$TARGET_OS/$repo"
    fi
    # 남은 검사 컨테이너(보조 DB 포함) 정리. rpmbuilder-·rpmtest- 는 예전 이름
    docker ps -aq --filter 'name=^dba-repo-test-' --filter 'name=^rpmbuilder-test-' --filter 'name=^rpmtest-' | xargs -r docker rm -f >/dev/null 2>&1 || true
    docker network ls -q --filter 'name=^dba-repo-test-net-' --filter 'name=^rpmbuilder-test-net-' | xargs -r docker network rm >/dev/null 2>&1 || true
  done
}

# 보관 정책 (publish-s3.sh prune). 기본은 확인만: 정리 대상이 어제와 달라졌을 때만 Slack 으로 알림.
#   PRUNE_DELETE=1 (그리고 MODE=publish) 일 때만 정리: repodata 에서 빼고, 하루 뒤 파일 삭제
run_prune() {  # run_prune <os>
  export TARGET_OS="$1"; unset TARGETS_FILE
  . "$AUTO_DIR/lib.sh"
  local sfx="" tag="[dba-repo]" out last cand del n sz act=--dry-run
  [ "$TARGET_OS" = al2023 ] || { sfx="-$TARGET_OS"; tag="[dba-repo/$TARGET_OS]"; }
  out="$DAY_LOG/prune$sfx.tsv"; last="$STATE_DIR/prune-last$sfx.tsv"
  [ "$MODE" = publish ] && [ "${PRUNE_DELETE:-0}" = 1 ] && act=--delete
  bash "$AUTO_DIR/publish-s3.sh" prune "$act" > "$out" 2> "$DAY_LOG/prune$sfx.log" \
    || { notify warn "$tag $HOST 보관 정책(prune) 실패" "*로그* \`$DAY_LOG/prune$sfx.log\`" prune_fail "$TARGET_OS"; return 0; }
  cand="$(awk -F'\t' '$1=="candidate" {printf "• %s: `%s`\n", $2, $3}' "$out")"
  read -r n sz < <(awk -F'\t' '$1=="candidate" {n++; s+=$4} END {printf "%d %.1f\n", n, s/1048576}' "$out")
  del="$(awk -F'\t' '$1=="deleted" {n++; s+=$4} END {if (n) printf "%d개 (%.1f MB)", n, s/1048576}' "$out")"
  if [ "$act" = --delete ]; then
    [ "$n" -gt 0 ] && notify info "$tag $HOST 보관 정책: ${n}개 (${sz} MB) repodata 에서 뺌" "파일은 ${PRUNE_DELAY_HOURS:-24}시간 뒤 삭제
$cand" prune "$TARGET_OS"
    [ -n "$del" ] && notify info "$tag $HOST 보관 정책: 파일 삭제 $del" "" prune "$TARGET_OS"
  elif [ "$n" -gt 0 ] && ! cmp -s <(grep '^candidate' "$out") <(grep '^candidate' "$last" 2>/dev/null); then
    notify info "$tag $HOST 보관 정책 확인: ${n}개 ${sz} MB" "지우지 않음 (PRUNE_DELETE=1 이면 정리)
$cand" prune "$TARGET_OS"
  fi
  cp "$out" "$last"
}

for os in al2023 $EXTRA_OS; do
  ( run_os "$os" ) || notify fail "[dba-repo/$os] $HOST 처리 중 오류" "*로그* \`$DAY_LOG\`" error "$os"
  ( run_prune "$os" ) || true
done

# 현황 페이지 (<BASE_URL>/status/index.html). 실패해도 배포 결과에는 영향 없음
bash "$AUTO_DIR/status-page.sh" "$DAY_LOG/check.tsv" >"$DAY_LOG/status-page.log" 2>&1 \
  || notify warn "[dba-repo] $HOST 현황 페이지 갱신 실패" "*로그* \`$DAY_LOG/status-page.log\`" status_page

# 묶는 기간이 끝났는데 그 뒤 같은 알림이 없던 것: 생략한 내용을 한 번 알림
while IFS=$'\t' read -r k t name text; do
  notify info "[dba-repo] $HOST 묶음 끝: $name" "$text" "$k" "${t#-}"
done < <(slack_py flush)

# 정리: 오래된 원본 tarball, 로그
find "$ROOT_DIR/sources" -maxdepth 1 -type f -mtime +"${SOURCES_KEEP_DAYS:-7}" -delete 2>/dev/null || true
find "$LOG_DIR" -mindepth 1 -maxdepth 1 -type d -mtime +90 -exec rm -rf {} + 2>/dev/null || true
log "종료"
