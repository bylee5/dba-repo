# test-inner.sh : percona-xtrabackup 설치 → 백업·복원 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log, start_unit, wait_unit / OLD_VER, NEW_VER, REPO_ID, REL, PKG
#   검사용 MySQL: test-env.sh 가 붙인 같은 메이저의 사내 mysql 저장소(/mysqlrepo)에서 설치해 기동
#   릴리스가 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

P=/opt/percona-xtrabackup
CMDS="xtrabackup xbstream xbcrypt xbcloud xbcloud_osenv"
B=/data/backup
UNIT=/usr/lib/systemd/system/mysqld.service
ERRLOG=/data/mysql/logs/error.log
# Percona 표기 (8.4.0.8 → 8.4.0-8): xtrabackup --version 에 이 값이 나옴
dash() { echo "${1%.*}-${1##*.}"; }
start_mysqld() { start_unit "$UNIT" "mysqladmin -uroot ping" "$ERRLOG" 600; }
stop_mysqld()  { run "mysqladmin -uroot shutdown"; wait_unit; }
sql() { mysql -uroot -N -B -e "$1" 2>/dev/null; }
# 백업 명령 (출력은 /tmp/xb.log, 실패하면 끝부분 표시). 접속·datadir 은 /etc/mysql/my.cnf 에서 읽음
xb() { xtrabackup "$@" >/tmp/xb.log 2>&1 || { tail -15 /tmp/xb.log | sed 's/^/      /'; return 1; }; }
xb_type() { sed -n 's/^backup_type = //p' "$1/xtrabackup_checkpoints" 2>/dev/null; }

run "dnf -y -q install findutils >/dev/null"
check "find 사용 가능" "command -v find"

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*'"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
for c in $CMDS; do
  check "/usr/local/bin/$c → $P/bin/$c"    "[ \"\$(readlink -f /usr/local/bin/$c)\" = $P/bin/$c ] && [ -x $P/bin/$c ]"
done
check "xtrabackup --version = $(dash $OLD_VER)" "xtrabackup --version 2>&1 | grep -q 'version $(dash $OLD_VER) '"
check "xbstream·xbcrypt·xbcloud --version"  "for c in xbstream xbcrypt xbcloud; do \$c --version 2>&1 | grep -q 'Ver $(dash $OLD_VER) ' || exit 1; done"
check "keyring 컴포넌트 (file, kmip, kms, vault)" "[ \$(ls $P/lib/plugin/component_keyring_*.so | wc -l) -eq 4 ]"
check "man 페이지"                          "[ -f $P/man/man1/xtrabackup.1 ]"
check "테스트 묶음·정적 라이브러리 안 담음"  "[ -z \"\$(find $P -name '*.a' -o -name '*-test' -o -name debug | head -1)\" ]"
check "Provides 에 번들 라이브러리 노출 안 됨" "! rpm -q --provides $PKG | grep -q '\\.so'"
check "Requires 에 번들 라이브러리 없음"    "! rpm -q --requires $PKG | grep -Eq 'lib(absl_|aio|gcrypt|procps|protobuf|sasl2|icu)'"
check "OS 의존성 설치됨 (libsystemd, libev, zstd)" "rpm -q systemd-libs libev zstd >/dev/null"
check "라이브러리 누락 없음 (ldd, 번들 포함 전체)" \
  "find $P -type f \\( -name '*.so*' -o -perm -u+x \\) -exec sh -c '[ \"\$(head -c 4 \"\$1\" | tail -c 3)\" = ELF ] && ldd \"\$1\"' _ {} \; 2>/dev/null \
     | awk '/not found/ {print \$1}' | sort -u | while read -r l; do [ -n \"\$(find $P -name \"\$l\" -print -quit)\" ] || echo \"\$l\"; done >/tmp/ldd-missing; \
   [ ! -s /tmp/ldd-missing ] || { sed 's/^/      없음: /' /tmp/ldd-missing; false; }"

# ---------- 7) 사내 mysql 로 백업·복원 ----------
log "7) 백업·복원 ($(dash $OLD_VER), 사내 mysql 패키지)"
# 가장 높은 버전의 mysql RPM 을 컨테이너 안으로 복사해 설치 (의존성은 OS 저장소에서)
#   Windows(Docker Desktop) 마운트에서 rpm 이 바로 풀면 큰 파일 읽기가 실패하는 일이 있어(cpio: read failed) 복사본으로 설치
MYSQL_RPM="$(ls /mysqlrepo/mysql-[0-9]*.rpm 2>/dev/null | sort -V | tail -1)"
run "cp '$MYSQL_RPM' /tmp/ && rpm -K --nosignature /tmp/$(basename "$MYSQL_RPM") | sed 's/^/    /'"
run "yum install -y --best /tmp/$(basename "$MYSQL_RPM")"
run "rpm -q mysql | sed 's/^/    /'"
if start_mysqld; then
  # 사내 mysql 은 root 에 만료된 임시 비밀번호를 건다 → 바꾸고 ~/.my.cnf [client] 에 둔다
  #   (mysql·mysqladmin·xtrabackup 모두 [client] 의 user/password 를 읽음)
  TMP_PW="$(sed -n 's/.*temporary password is generated for root@localhost: //p' "$ERRLOG" | tail -1)"
  run "mysql -uroot -p\"\$TMP_PW\" --connect-expired-password -e \"ALTER USER 'root'@'localhost' IDENTIFIED BY 'XbTest-2026x'\" 2>/dev/null"
  printf '[client]\nuser=root\npassword=XbTest-2026x\n' > /root/.my.cnf; chmod 600 /root/.my.cnf
  SRV="$(sql 'select version()')"
  check "MySQL 기동 ($SRV)"                "[ -n '$SRV' ]"
  run "mysql -uroot -e \"create database xbtest; create table xbtest.t (id int primary key auto_increment, v varchar(40)); \
       insert into xbtest.t (v) with recursive s(n) as (select 1 union all select n+1 from s where n < 1000) select concat('row', n) from s\""
  check "전체 백업 (my.cnf 만으로)"         "rm -rf $B; mkdir -p $B && xb --backup --target-dir=$B/full && [ \"\$(xb_type $B/full)\" = full-backuped ]"
  run "mysql -uroot -e \"insert into xbtest.t (v) select concat('inc', id) from xbtest.t where id <= 500\""
  check "증분 백업"                         "xb --backup --target-dir=$B/inc1 --incremental-basedir=$B/full && [ \"\$(xb_type $B/inc1)\" = incremental ]"
  check "스트림 백업 (xbstream)"            "mkdir -p $B/stream && xtrabackup --backup --stream=xbstream --target-dir=/tmp/xbs 2>/tmp/xbs.log | xbstream -x -C $B/stream && [ \"\$(xb_type $B/stream)\" = full-backuped ]"
  check "압축 백업 → 풀기 (zstd)"           "xb --backup --compress=zstd --target-dir=$B/cmp && ls $B/cmp/xbtest/*.zst >/dev/null 2>&1 && xb --decompress --remove-original --target-dir=$B/cmp && ! ls $B/cmp/xbtest/*.zst >/dev/null 2>&1"
  KEY="$(head -c 24 /dev/urandom | base64)"
  check "암호화 백업 → 풀기 (AES256)"       "xb --backup --encrypt=AES256 --encrypt-key='$KEY' --target-dir=$B/enc && ls $B/enc/xbtest/*.xbcrypt >/dev/null 2>&1 && xb --decrypt=AES256 --encrypt-key='$KEY' --remove-original --target-dir=$B/enc && [ \"\$(xb_type $B/enc)\" = full-backuped ]"
  check "준비: 전체 (--apply-log-only)"     "xb --prepare --apply-log-only --target-dir=$B/full"
  check "준비: 증분 합치기"                 "xb --prepare --target-dir=$B/full --incremental-dir=$B/inc1"
  check "준비 완료 (full-prepared)"         "[ \"\$(xb_type $B/full)\" = full-prepared ]"
  stop_mysqld
  run "mv /data/mysql/data /data/mysql/data.before-restore && mkdir /data/mysql/data && chown mysql:mysql /data/mysql/data"
  check "복원 (--copy-back, my.cnf 의 datadir)" "xb --copy-back --target-dir=$B/full && chown -R mysql:mysql /data/mysql/data"
  if start_mysqld; then
    check "복원된 서버 기동"                "mysqladmin -uroot ping"
    check "복원 데이터 1500건 (전체 1000 + 증분 500)" "[ \"\$(sql 'select count(*) from xbtest.t')\" = 1500 ]"
  else
    check "복원된 서버 기동" "false"
  fi
else
  check "MySQL 기동" "false"
fi

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ] && [ "${OLD_REL:-$REL}" = "$REL" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update $PKG"
  run "yum check-update $PKG; [ \$? -eq 100 ]"
  run "yum update -y --best $PKG"
  run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
  check "xtrabackup --version = $(dash $NEW_VER)" "xtrabackup --version 2>&1 | grep -q 'version $(dash $NEW_VER) '"
  check "명령어 링크 유지"                 "[ \"\$(readlink -f /usr/local/bin/xtrabackup)\" = $P/bin/xtrabackup ]"
  check "새 버전으로 백업·준비"            "xb --backup --target-dir=$B/after-update && xb --prepare --target-dir=$B/after-update && [ \"\$(xb_type $B/after-update)\" = full-prepared ]"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG"
check "패키지 삭제됨"                      "! rpm -q $PKG"
check "$P 삭제됨"                          "[ ! -e $P ] || { find $P | head -5 | sed 's/^/      남음: /'; false; }"
check "명령어 링크 삭제됨"                 "for c in $CMDS; do [ ! -e /usr/local/bin/\$c ] && [ ! -L /usr/local/bin/\$c ] || exit 1; done"
check "mysql 은 그대로"                    "rpm -q mysql >/dev/null && mysqladmin -uroot ping >/dev/null 2>&1"
check "백업 파일 유지"                     "[ -f $B/full/xtrabackup_checkpoints ]"
mysqladmin -uroot shutdown >/dev/null 2>&1; wait_unit
