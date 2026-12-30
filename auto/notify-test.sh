#!/usr/bin/env bash
# auto/notify-test.sh : Slack 알림 모양 시험 (빌드 서버에서, 실제 채널로 예시 알림 4개를 보냄)
#   종류마다 하나씩: 성공(파란색) · 실패(빨간색) · 주의(주황색) · 알림(회색). 배포·S3 는 건드리지 않음
#   사용: bash auto/notify-test.sh        (auto.conf 의 SLACK_* 설정을 그대로 씀)
#   버튼도 실제 설정(alerts.json)에 적용되므로 시험 뒤 "해제"를 누를 것. 끄거나 묶은 종류는 보내지 않음
set -uo pipefail
. "$(dirname "$0")/lib.sh"
HOST="$(hostname -s)"
st=$(( $(date +%s) - 23*60 ))     # 23분 전에 시작한 것으로
t="[테스트] "

notify ok   "${t}[dba-repo] $HOST mysql84 8.4.14-1 배포 성공" \
  "$(time_line 완료 "$st")\n*검사* \`PASS 87 / FAIL 0\` · *구성 요소* \`server_audit 0.7.0\`\nyum 반영: 최대 1시간 (metadata_expire)" deploy_ok al2023/mysql84
notify fail "${t}[dba-repo] $HOST postgresql19 19.1-1 배포 실패" \
  "S3 는 바뀌지 않음\n$(time_line 실패 "$st")\n*로그* \`$LOG_DIR/<날짜>/postgresql19-19.1-1.log\`\n\`\`\`    [FAIL] 업데이트 후 서비스 기동\n==> 결과: PASS 41 / FAIL 2\`\`\`" deploy_fail al2023/postgresql19
notify warn "${t}[dba-repo] $HOST 자동 배포 보류 중" "*보류 파일* \`$HOLD_FILE\` (지우면 다음 실행부터 재개)" hold
notify info "${t}[dba-repo] $HOST 새 버전 확인 결과 (MODE=$MODE)" \
  "• mysql84: \`mysql 8.4.13.1\` → \`8.4.14\`
• mysql97: \`mysql 9.7.1-3\` → \`9.7.1-4\` 재빌드 (server_audit 0.7.0 → 0.8.0)
• mongodb90: \`mongodb 9.0.7\` → \`9.0.8\` (보류)" check al2023
log "보냄: 4개 (전송 실패는 위 로그에 'Slack 전송 실패' 로 남음)"
