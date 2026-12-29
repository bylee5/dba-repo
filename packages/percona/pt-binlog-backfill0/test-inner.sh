# test-inner.sh : pt-binlog-backfill 설치 → 실제 binlog 로 다시 적용 → 업데이트 → 삭제 검사 (6~9단계)
#   test-rpm.sh 가 공통 부분(검사 함수, 저장소 설정 2~5단계) 뒤에 붙여 컨테이너에서 실행한다.
#   사용 가능: run, check, log, start_unit, wait_unit / OLD_VER, NEW_VER, REPO_ID, REL, PKG
#   검사용 MySQL: test-env.sh 가 붙인 사내 mysql 저장소(/mysqlrepo)에서 설치
#     원본 = mysql 패키지 서버 (binlog·GTID 켬, 3306), 대상 = 같은 바이너리로 띄운 두 번째 인스턴스 (3307, server_id 2)
#   릴리스가 하나뿐이면 OLD_VER = NEW_VER 이고 업데이트 단계(8)는 생략한다.

P=/opt/pt-binlog-backfill
UNIT=/usr/lib/systemd/system/mysqld.service
ERRLOG=/data/mysql/logs/error.log
BL=/data/mysql/binlog
SRC_PW=PtbbTest2026x
SRC_DSN="S=/tmp/mysql.sock,u=root,p=$SRC_PW"
TGT_DSN="S=/tmp/target.sock,u=root,p=$SRC_PW"
start_mysqld() { start_unit "$UNIT" "mysqladmin -uroot ping" "$ERRLOG" 600; }
src() { mysql -N -B -e "$1" 2>/dev/null; }
tgt() { mysql --no-defaults -S /tmp/target.sock -uroot -p"$SRC_PW" -N -B -e "$1" 2>/dev/null; }
# pt-binlog-backfill 실행 (출력은 /tmp/pb.log, 실패하면 끝부분 표시)
pb() { pt-binlog-backfill "$@" >/tmp/pb.log 2>&1 || { tail -15 /tmp/pb.log | sed 's/^/      /'; return 1; }; }

# ---------- 6) 이전 버전 설치 ----------
log "6) 특정 버전 설치: $PKG-$OLD_VER"
run "yum install -y --best '$PKG-$OLD_VER-${OLD_REL:-$REL}.*'"
run "yum list installed $PKG 2>/dev/null | grep -E '^$PKG\.' | sed 's/^/    /'"
check "설치 버전 $OLD_VER"                 "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$OLD_VER'"
check "설치 Release ${OLD_REL:-$REL}"      "rpm -q --qf '%{RELEASE}' $PKG | grep -q '^${OLD_REL:-$REL}\.'"
check "설치 저장소 @$REPO_ID"              "yum list installed $PKG 2>/dev/null | grep -q '@$REPO_ID'"
check "Epoch 2"                            "rpm -q --qf '%{EPOCH}' $PKG | grep -qx 2"
check "/usr/local/bin/pt-binlog-backfill → $P/bin/pt-binlog-backfill" \
  "[ \"\$(readlink -f /usr/local/bin/pt-binlog-backfill)\" = $P/bin/pt-binlog-backfill ]"
check "PATH 에서 실행됨"                   "command -v pt-binlog-backfill | grep -qx /usr/local/bin/pt-binlog-backfill"
check "--version = $OLD_VER"               "pt-binlog-backfill --version | grep -q '^pt-binlog-backfill $OLD_VER '"
check "필요한 패키지 없음 (정적 실행 파일)" "! rpm -q --requires $PKG | grep -Ev '^(rpmlib|/bin/sh)' | grep -q ."

# ---------- 7) 원본 → 대상 다시 적용 ----------
log "7) 실제 binlog 로 다시 적용 ($OLD_VER, 사내 mysql 패키지)"
# 가장 높은 버전의 mysql RPM 을 컨테이너 안으로 복사해 설치 (Windows 마운트에서 바로 풀면 큰 파일 읽기가 실패하는 일이 있음)
MYSQL_RPM="$(ls /mysqlrepo/mysql-[0-9]*.rpm 2>/dev/null | sort -V | tail -1)"
run "cp '$MYSQL_RPM' /tmp/ && yum install -y --best /tmp/$(basename "$MYSQL_RPM") >/dev/null"
run "rpm -q mysql | sed 's/^/    /'"
check "mysqlbinlog 이 PATH 에 있음 (mysql 패키지)" "command -v mysqlbinlog"
# 원본: 사내 my.cnf 는 binlog 가 꺼져 있다 → 운영에서처럼 켠다 (log_bin = /data/mysql/binlog/mysql-bin)
run "sed -i -e 's/^disable_log_bin/#disable_log_bin/' -e 's/^#log_bin /log_bin /' /etc/mysql/my.cnf && install -d -o mysql -g mysql $BL"
if start_mysqld; then
  TMP_PW="$(sed -n 's/.*temporary password is generated for root@localhost: //p' "$ERRLOG" | tail -1)"
  run "mysql -uroot -p\"\$TMP_PW\" --connect-expired-password -e \"ALTER USER 'root'@'localhost' IDENTIFIED BY '$SRC_PW'\" 2>/dev/null"
  printf '[client]\nuser=root\npassword=%s\n' "$SRC_PW" > /root/.my.cnf; chmod 600 /root/.my.cnf
  check "원본 기동, binlog·GTID 켜짐"       "[ \"\$(src 'select @@log_bin, @@gtid_mode')\" = \"\$(printf '1\tON')\" ]"
else
  check "원본 기동" "false"
fi
# 대상: 두 번째 인스턴스 (설정 파일 없이, 비밀번호 없는 root, server_id 2)
run "install -d -o mysql -g mysql /data/target && runuser -u mysql -- /opt/mysql/bin/mysqld --no-defaults --initialize-insecure --basedir=/opt/mysql --datadir=/data/target/data >/data/target/init.log 2>&1"
runuser -u mysql -- /opt/mysql/bin/mysqld --no-defaults --basedir=/opt/mysql --datadir=/data/target/data \
  --port=3307 --socket=/tmp/target.sock --mysqlx=OFF --server-id=2 \
  --log-error=/data/target/error.log --pid-file=/data/target/mysqld.pid >/dev/null 2>&1 &
for _ in $(seq 1 120); do mysqladmin --no-defaults -S /tmp/target.sock -uroot ping >/dev/null 2>&1 && break; sleep 1; done
# pt-binlog-backfill 은 ~/.my.cnf 의 비밀번호를 대상 접속에도 쓰므로 대상 root 도 같은 비밀번호로 맞춘다
run "mysql --no-defaults -S /tmp/target.sock -uroot -e \"ALTER USER 'root'@'localhost' IDENTIFIED BY '$SRC_PW'\""
check "대상 기동 (3307, server_id 2)"      "[ \"\$(tgt 'select @@server_id')\" = 2 ]"

# 같은 시작 상태: 두 서버에 같은 테이블·행 200건
SETUP="create database shop; create table shop.t (id int primary key, v varchar(20), n int); create table shop.u (id int primary key);
insert into shop.t with recursive s(i) as (select 1 union all select i+1 from s where i < 200) select i, concat('row', i), i from s"
run "mysql -e \"$SETUP\" && mysql --no-defaults -S /tmp/target.sock -uroot -p$SRC_PW -e \"$SETUP\" 2>/dev/null"
# 이 지점부터의 원본 변경을 대상에 다시 적용한다
read -r F POS < <(src 'show binary log status' | awk '{print $1, $2}')
log "    시작 지점: $F:$POS"
run "mysql -e \"delete from shop.t where id <= 20; update shop.t set n = n + 1000 where id between 50 and 59;
  insert into shop.t with recursive s(i) as (select 201 union all select i+1 from s where i < 210) select i, concat('new', i), i from s;
  insert into shop.u values (1), (2), (3); flush binary logs\""
check "원본: t 190건, u 3건"               "[ \"\$(src 'select count(*) from shop.t')\" = 190 ] && [ \"\$(src 'select count(*) from shop.u')\" = 3 ]"
BINLOGS="$(ls $BL/mysql-bin.[0-9]* | tr '\n' ' ')"
RANGE="--start-file $F --start-position $POS"

check "locate: GTID 위치 찾기"             "pb locate $BINLOGS --gtid \"\$(src 'select @@server_uuid')\":1 || pb locate $BINLOGS --datetime '2000-01-01 00:00:00'"
check "prepare: t 의 삭제·입력/수정만"      "rm -rf /tmp/job && pb prepare $BINLOGS $RANGE -o /tmp/job --deletes shop.t --insupd shop.t && sed 's/^/      /' /tmp/pb.log | tail -12 && [ -s /tmp/job/deletes/shop.t.sql ] && [ -s /tmp/job/insupd/shop.t.sql ]"
check "prepare: u 는 고르지 않아 파일 없음" "! ls /tmp/job/*/shop.u.sql >/dev/null 2>&1"
check "conflicts: 대상과 충돌 없음 (읽기 전용)" "pb conflicts $BINLOGS $RANGE --include shop.t --target $TGT_DSN"
check "apply (dry run): 대상 그대로"        "pb apply /tmp/job/deletes --target $TGT_DSN && [ \"\$(tgt 'select count(*) from shop.t')\" = 200 ]"
check "apply --execute: 삭제"               "pb apply /tmp/job/deletes --execute --log-dir /tmp/log_del --target $TGT_DSN && [ \"\$(tgt 'select count(*) from shop.t')\" = 180 ]"
check "apply --execute: 입력·수정"          "pb apply /tmp/job/insupd --execute --log-dir /tmp/log_ins --target $TGT_DSN && [ \"\$(tgt 'select count(*) from shop.t')\" = 190 ]"
check "대상 t = 원본 t (CHECKSUM TABLE)"    "[ \"\$(src 'checksum table shop.t' | cut -f2)\" = \"\$(tgt 'checksum table shop.t' | cut -f2)\" ]"
check "대상 u 는 바꾸지 않음"               "[ \"\$(tgt 'select count(*) from shop.u')\" = 0 ]"
check "verify: 대상이 binlog 의 최종 상태"  "pb verify $BINLOGS $RANGE --include shop.t --target $TGT_DSN"
check "이미 적용한 파일은 다시 적용하지 않음" "! pb apply /tmp/job/deletes --execute --log-dir /tmp/log_del --target $TGT_DSN && grep -q 'these files were applied before' /tmp/pb.log"
check "--resume: 적용한 파일 건너뜀, 데이터 그대로" "pb apply /tmp/job/deletes --execute --resume --log-dir /tmp/log_del --target $TGT_DSN && [ \"\$(src 'checksum table shop.t' | cut -f2)\" = \"\$(tgt 'checksum table shop.t' | cut -f2)\" ]"
check "원본 서버에는 적용 거부 (binlog 를 쓴 server_id)" "! pb apply /tmp/job/deletes --execute --log-dir /tmp/log_src --target $SRC_DSN && grep -q \"STOP: the target's server_id\" /tmp/pb.log && [ \"\$(src 'select count(*) from shop.t')\" = 190 ]"

# ---------- 8) 업데이트 ----------
if [ "$OLD_VER" = "$NEW_VER" ] && [ "${OLD_REL:-$REL}" = "$REL" ]; then
  log "8) 업데이트 검사 생략: 저장소의 릴리스가 하나뿐 ($NEW_VER)"
else
  log "8) 업데이트: yum update $PKG"
  run "yum check-update $PKG; [ \$? -eq 100 ]"
  run "yum update -y --best $PKG"
  check "설치 버전 $NEW_VER"               "rpm -q --qf '%{VERSION}' $PKG | grep -qx '$NEW_VER'"
  check "패키지가 하나만 설치됨"           "[ \$(rpm -q $PKG | wc -l) -eq 1 ]"
  check "--version = $NEW_VER"             "pt-binlog-backfill --version | grep -q '^pt-binlog-backfill $NEW_VER '"
  check "verify 다시 실행"                 "pb verify $BINLOGS $RANGE --include shop.t --target $TGT_DSN"
fi

# ---------- 9) 삭제 ----------
log "9) 삭제: yum remove $PKG"
run "yum remove -y $PKG"
check "패키지 삭제됨"                      "! rpm -q $PKG"
check "$P 삭제됨"                          "[ ! -e $P ]"
check "명령어 링크 삭제됨"                 "[ ! -e /usr/local/bin/pt-binlog-backfill ] && [ ! -L /usr/local/bin/pt-binlog-backfill ]"
check "mysql 은 그대로"                    "rpm -q mysql >/dev/null"
mysqladmin --no-defaults -S /tmp/target.sock -uroot -p"$SRC_PW" shutdown >/dev/null 2>&1
mysqladmin -uroot shutdown >/dev/null 2>&1; wait_unit
