# auto/lib.sh : 자동 배포 스크립트 공통 함수 (source 해서 사용)

AUTO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$AUTO_DIR/.." && pwd)"

# ---------- 설정 ----------
# 서버 설정 파일 (git 에 없음). 예시는 auto/auto.conf.example
AUTO_CONF="${AUTO_CONF:-/etc/dba-repo/auto.conf}"
# 환경변수로 준 TARGET_OS 가 설정 파일보다 우선 (run-daily.sh 가 OS 마다 TARGET_OS=<os> 로 실행)
_TARGET_OS_ENV="${TARGET_OS:-}"
[ -f "$AUTO_CONF" ] && . "$AUTO_CONF"
BUCKET="${BUCKET:-dba-repo}"
REGION="${REGION:-ap-northeast-2}"
TARGET_OS="${_TARGET_OS_ENV:-${TARGET_OS:-al2023}}"
EXTRA_OS="${EXTRA_OS:-}"     # 기본 OS 다음에 함께 처리할 OS (공백 구분, 예: alinux4 → targets-alinux4.conf)
ARCH="${ARCH:-x86_64}"
BASE_URL="${BASE_URL:-https://$BUCKET.s3.$REGION.amazonaws.com}"
STATE_DIR="${STATE_DIR:-/var/lib/dba-repo}"          # S3 저장소 사본, 작업 공간
LOG_DIR="${LOG_DIR:-/var/log/dba-repo}"
GPG_NAME="${GPG_NAME:-DBA Package Signing}"         # 서명 키 (gpg 의 이름 또는 키 ID)
GPG_KEY_FILE_NAME="${GPG_KEY_FILE_NAME:-RPM-GPG-KEY-DBA}"
SLACK_WEBHOOK_FILE="${SLACK_WEBHOOK_FILE:-/etc/dba-repo/slack-webhook}"
SLACK_BOT_TOKEN_FILE="${SLACK_BOT_TOKEN_FILE:-/etc/dba-repo/slack-bot-token}"   # xoxb- (있으면 버튼 달린 메시지)
SLACK_APP_TOKEN_FILE="${SLACK_APP_TOKEN_FILE:-/etc/dba-repo/slack-app-token}"   # xapp- (버튼 클릭 받기)
# 대상 목록: 기본 OS(al2023)는 targets.conf, 다른 OS 는 targets-<os>.conf (예: targets-alinux4.conf)
if [ "$TARGET_OS" = al2023 ]; then TARGETS_FILE="${TARGETS_FILE:-$AUTO_DIR/targets.conf}"
else TARGETS_FILE="${TARGETS_FILE:-$AUTO_DIR/targets-$TARGET_OS.conf}"; fi
HOLD_FILE="${HOLD_FILE:-/etc/dba-repo/hold}"         # 있으면 전체 보류, hold-<저장소 ID> 는 그 저장소만
MODE="${MODE:-notify}"                               # notify: 확인·알림만 / publish: 빌드·검사·S3 배포까지

S3_YUM="s3://$BUCKET/yum/$TARGET_OS/$ARCH"
MIRROR_DIR="$STATE_DIR/yum/$TARGET_OS/$ARCH"

# ---------- Alibaba Cloud OSS 사본 (선택) ----------
# OSS_OS 에 있는 OS 의 저장소는 S3 에 올린 뒤 같은 내용을 OSS 에도 올린다 (알리바바 서버가 S3 대신 OSS 를 읽음).
# 업로드는 ossutil (자격 증명은 ossutil 설정 파일, git 에 넣지 않음). OSS_BUCKET 이 비어 있으면 사용 안 함.
OSS_BUCKET="${OSS_BUCKET:-}"
OSS_REGION="${OSS_REGION:-cn-hangzhou}"
OSS_OS="${OSS_OS:-alinux4}"                                         # 공백으로 구분
OSS_ENDPOINT="${OSS_ENDPOINT:-https://oss-$OSS_REGION.aliyuncs.com}"  # 업로드용 (빌드 서버 → OSS, 공개 엔드포인트)
OSS_BASE_URL="${OSS_BASE_URL:-https://$OSS_BUCKET.oss-$OSS_REGION-internal.aliyuncs.com}"  # 클라이언트용 (같은 리전 내부 엔드포인트)
OSSUTIL="${OSSUTIL:-ossutil}"
OSSUTIL_CONFIG="${OSSUTIL_CONFIG:-/etc/dba-repo/ossutil.conf}"     # AccessKey 가 든 ossutil 설정 파일 (0600)
oss_enabled() { [ -n "$OSS_BUCKET" ] && [[ " $OSS_OS " == *" $TARGET_OS "* ]]; }

# 이 OS 의 클라이언트가 읽는 주소 (.repo 의 baseurl·gpgkey, dba-release)
if oss_enabled; then CLIENT_BASE_URL="${OSS_BASE_URL%/}"; else CLIENT_BASE_URL="${BASE_URL%/}"; fi
# .repo·dba-release.rpm 고정 주소: 기본 OS 는 repos/, 다른 OS 는 repos/<os>/ (같은 저장소 ID 가 OS 마다 있으므로)
if [ "$TARGET_OS" = al2023 ]; then REPOS_PREFIX="repos"; else REPOS_PREFIX="repos/$TARGET_OS"; fi

# ---------- 출력 ----------
log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }
die()  { log "[오류] $*"; exit 1; }

# ---------- Slack 알림 (토큰·웹훅 파일이 모두 없으면 로그만) ----------
# notify <색> <제목> [본문] [종류] [대상]   색: ok(성공, 파란색) fail(실패, 빨간색) warn(주의, 주황색) info(알림, 회색)
#   종류(slack-alert.py 의 KINDS, 예: deploy_fail)와 대상(예: al2023/mysql84)이 있으면 끄기·묶기 설정을 따른다
#   봇 토큰과 SLACK_CHANNEL 이 있으면 버튼 달린 메시지로, 없거나 실패하면 웹훅으로 보낸다
#   attachment 한 개로 보낸다: 제목 예: "[dba-repo] <호스트> mysql84 8.4.14-1 배포 성공", 본문은 Slack mrkdwn (*굵게*)
#   SLACK_CHANNEL·SLACK_USERNAME·SLACK_ICON 은 레거시 웹훅에서만 적용 (앱 웹훅은 앱에서 정한 채널·이름)
#   본문의 \n 은 줄바꿈으로 바꾼다. SLACK_PROXY 가 있으면 그 프록시로 보냄 (curl -x)
slack_env() { export STATE_DIR SLACK_BOT_TOKEN_FILE SLACK_APP_TOKEN_FILE SLACK_CHANNEL="${SLACK_CHANNEL:-}" SLACK_PROXY="${SLACK_PROXY:-}" SLACK_ALLOWED_USERS="${SLACK_ALLOWED_USERS:-}"; }
slack_py()  { ( slack_env; exec python3 "$AUTO_DIR/slack-alert.py" "$@" ); }
notify() {
  local kind="$1" title="$2" text="${3:-}" akind="${4:-}" target="${5:-}" color note rc=0
  text="${text//\\n/$'\n'}"     # 본문의 \n 은 줄바꿈
  case "$kind" in ok) color='#0000FF' ;; fail) color='#FF0000' ;; warn) color='#FFA500' ;; *) color='#808080' ;; esac
  log "알림($kind): $title"
  if [ -n "$akind" ]; then
    note="$(slack_py gate "$akind" "$target" "$title")" || rc=$?
    [ "$rc" -ne 10 ] || { log "    (보내지 않음: $akind $target 끔 또는 묶는 중, 설정: auto/alerts.sh)"; return 0; }
    [ -z "$note" ] || text="${text:+$text$'\n'}$note"      # 묶는 동안 생략한 알림
  fi
  if [ -s "$SLACK_BOT_TOKEN_FILE" ] && [ -n "${SLACK_CHANNEL:-}" ]; then
    slack_py send "$color" "$title" "$text" "$akind" "$target" && return 0
    log "    Slack 봇 전송 실패 → 웹훅으로 시도"
  fi
  [ -s "$SLACK_WEBHOOK_FILE" ] || { log "    (Slack 웹훅 파일 없음: $SLACK_WEBHOOK_FILE)"; return 0; }
  python3 - "$color" "$title" "$text" "${SLACK_CHANNEL:-}" "${SLACK_USERNAME:-dba-repo}" "${SLACK_ICON:-}" <<'PY' \
    | curl -sf --max-time 30 ${SLACK_PROXY:+-x "$SLACK_PROXY"} -H 'Content-Type: application/json' -d @- "$(cat "$SLACK_WEBHOOK_FILE")" >/dev/null \
    || log "    Slack 전송 실패"
import json, sys
color, title, text, channel, username, icon = sys.argv[1:7]
p = {"username": username,
     "attachments": [{"color": color, "title": title, "fallback": title, "text": text, "mrkdwn_in": ["text"]}]}
if channel: p["channel"] = channel
if icon: p["icon_emoji"] = icon
print(json.dumps(p))   # \uXXXX 로 내보내 서버 로캘과 무관
PY
}

# 알림 본문 한 줄: "*시작* `2026-12-31 03:00:05` → *<끝 이름>* `03:23:40` (23분)" (값은 칩=인라인 코드) (같은 날이면 끝은 시각만)
time_line() {  # time_line <끝 이름> <시작 epoch>
  local st="$2" now; now=$(date +%s)
  local s e; s="$(date -d "@$st" '+%F %T')"; e="$(date -d "@$now" '+%F %T')"
  [ "${e%% *}" = "${s%% *}" ] && e="${e#* }"
  printf '*시작* `%s` → *%s* `%s` (%d분)' "$s" "$1" "$e" $(( (now-st)/60 ))
}

# ---------- 대상 저장소 목록 ----------
targets() { sed -e 's/#.*//' -e 's/[[:space:]]//g' "$TARGETS_FILE" | grep -v '^$'; }

held() {  # held <저장소 ID>
  [ -e "$HOLD_FILE" ] || [ -e "$(dirname "$HOLD_FILE")/hold-$1" ]
}

# ---------- 패키지 정보 ----------
pkg_dir() {  # pkg_dir <저장소 ID>
  local d
  for d in "$ROOT_DIR"/packages/*/"$1"; do [ -f "$d/$1.spec" ] && { echo "$d"; return; }; done
  return 1
}

# 패키지의 test-env.sh 를 읽어 PKG, VER_MACRO, VER_PREFIX, version_url, list_versions 를 정의
load_pkg_env() {  # load_pkg_env <저장소 ID>
  PKG_DIR="$(pkg_dir "$1")" || die "패키지 폴더 없음: packages/*/$1"
  SPEC="$PKG_DIR/$1.spec"
  BASE_DIR="$ROOT_DIR"     # test-env.sh 가 쓰는 변수 (test-rpm.sh 와 같게)
  local env="$PKG_DIR/test-env.sh"
  [ -f "$env" ] || env="$PKG_DIR/../common/test-env.sh"
  unset TEST_REPOS
  unset -f list_versions version_url test_setup test_cleanup build_defines list_components 2>/dev/null || true
  # shellcheck source=/dev/null
  . "$env"
}

# ---------- 저장소 안의 버전 ----------
# 파일 이름 <PKG>-<버전>-<Release>.<태그>.<arch>.rpm 에서 "버전 Release번호" 를 뽑음
rpm_versions() {  # rpm_versions <PKG>  (stdin: 파일 이름 목록)
  local pkg="$1"
  sed -n "s/^$(printf '%s' "$pkg" | sed 's/[.]/\\./g')-\([0-9][0-9.]*\)-\([0-9]\{1,\}\)\..*\.rpm$/\1 \2/p" \
    | sort -t' ' -k1,1V -k2,2n
}
s3_list() {  # s3_list <저장소 ID> : S3 저장소의 RPM 파일 이름
  aws s3 ls "$S3_YUM/$1/" 2>/dev/null | awk '{print $4}' | grep '\.rpm$' || true
}
latest_in_s3() {  # latest_in_s3 <저장소 ID> <PKG> → "버전 Release번호" (없으면 빈 값)
  s3_list "$1" | rpm_versions "$2" | tail -1
}
# S3 에 RPM 을 올린 시각 (epoch 초, 여러 아키텍처면 가장 늦은 것). 없으면 빈 값
s3_uploaded() {  # s3_uploaded <저장소 ID> <PKG> <버전> <Release번호>
  local d t f last=""
  while read -r d t _ f; do
    [[ "$f" == "$2-$3-$4."*.rpm ]] || continue
    t="$(date -d "$d $t" +%s 2>/dev/null)" || continue
    [ -z "$last" ] || [ "$t" -gt "$last" ] && last="$t"
  done < <(aws s3 ls "$S3_YUM/$1/" 2>/dev/null)
  echo "$last"
}

# S3 저장소의 RPM 이 제공(Provides)하는 기능의 버전. RPM 을 받지 않고 repodata 의 primary.xml 에서 읽음
#   s3_provides <저장소 ID> <PKG> <버전> <Release번호> <Provides 이름>  → 버전 (없으면 빈 값)
#   예) s3_provides mysql84 mysql 8.4.13.1 4 mysql-server-audit → 0.4.1
s3_provides() {
  local base="$S3_YUM/$1/repodata" primary
  primary="$(aws s3 cp "$base/repomd.xml" - 2>/dev/null \
    | grep -oE 'href="repodata/[^"]*-primary\.xml\.gz"' | head -1 | sed 's/^href="repodata\///; s/"$//')"
  [ -n "$primary" ] || return 0
  aws s3 cp "$base/$primary" - 2>/dev/null | gzip -dc 2>/dev/null | python3 -c '
import sys, xml.etree.ElementTree as ET
pkg, ver, rel, cap = sys.argv[1:5]
ns = {"c": "http://linux.duke.edu/metadata/common", "rpm": "http://linux.duke.edu/metadata/rpm"}
for p in ET.parse(sys.stdin).getroot().findall("c:package", ns):
    v = p.find("c:version", ns)
    if p.findtext("c:name", namespaces=ns) != pkg or v.get("ver") != ver or v.get("rel").split(".")[0] != rel:
        continue
    for e in p.findall("c:format/rpm:provides/rpm:entry", ns):
        if e.get("name") == cap:
            print(e.get("ver") or ""); sys.exit(0)
' "$2" "$3" "$4" "$5" || true
}
