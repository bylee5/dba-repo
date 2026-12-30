#!/usr/bin/env bash
# =============================================================================
# auto/alerts.sh : Slack 알림 종류별 켜기·끄기, 반복 묶기 (Slack 메시지의 버튼과 같은 설정)
#
#   bash auto/alerts.sh                              지금 설정 (종류 이름 확인)
#   bash auto/alerts.sh off deploy_ok                그 종류를 끔 (on: 다시 켬)
#   bash auto/alerts.sh mute deploy_fail al2023/mysql84 7    7일간 묶음 (unmute: 해제)
#        대상: 배포는 <os>/<저장소 ID>, 확인·보관 정책·오류는 <os>, 그 밖은 "" (빈 값)
#   bash auto/alerts.sh setup                        버튼 서비스용 slack_sdk 설치 ($STATE_DIR/slack-venv)
#   bash auto/alerts.sh listen                       버튼 클릭 받기 (dba-repo-slack.service 가 실행)
# =============================================================================
set -euo pipefail
. "$(dirname "$0")/lib.sh"
VENV="$STATE_DIR/slack-venv"

case "${1:-list}" in
  setup)
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install -q --disable-pip-version-check ${SLACK_PROXY:+--proxy "$SLACK_PROXY"} \
      --no-deps --only-binary=:all: --require-hashes -r "$AUTO_DIR/slack-requirements.txt"
    log "설치됨: $("$VENV/bin/pip" --disable-pip-version-check list 2>/dev/null | grep -i slack)" ;;
  listen)
    [ -x "$VENV/bin/python" ] || die "slack_sdk 없음: bash auto/alerts.sh setup"
    slack_env; exec "$VENV/bin/python" "$AUTO_DIR/slack-alert.py" listen ;;
  *) slack_env; exec python3 "$AUTO_DIR/slack-alert.py" "$@" ;;
esac
