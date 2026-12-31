# dba-repo 운영자 매뉴얼

> 대상: DB 운영자(DBA) · 기준일: 2026-12-30
>
> 이 문서는 **서버에 저장소를 등록하고, 패키지를 설치·설정·업데이트하고, 문제를 해결하는 방법**을 다룬다.
> 빌드·자동 배포 구조는 [auto/README.md](../auto/README.md), 패키지 규칙과 폴더 구조는 [README.md](../README.md) 를 본다.
> 주소의 `<버킷>`, `<리전>` 은 실제 값으로 바꿔 쓴다.

목차

1. [개요](#1-개요)
2. [저장소 설정](#2-저장소-설정)
3. [설치](#3-설치)
4. [설정 파일](#4-설정-파일)
5. [MySQL 감사 플러그인 (server_audit)](#5-mysql-감사-플러그인-server_audit)
6. [업그레이드와 롤백](#6-업그레이드와-롤백)
7. [모니터링 도구](#7-모니터링-도구)
8. [현황 페이지](#8-현황-페이지)
9. [트러블슈팅·FAQ](#9-트러블슈팅faq)

## 1. 개요

### 구성도

![AWS 구성도](images/architecture-aws.png)

![Alibaba Cloud 구성도](images/architecture-alibaba.png)

*빌드 · 서명은 AWS 빌드 서버 한 곳에서만 하고, 알리바바 OSS 는 S3 의 사본이다. 자세한 흐름은 [구조와 자동 배포](architecture.md).*

### 저장소 구조

```
s3://<버킷>/
├── yum/al2023/x86_64/<저장소 ID>/    Amazon Linux 2023 용 RPM + repodata (서명)
├── yum/alinux4/x86_64/<저장소 ID>/   Alibaba Cloud Linux 4 용 (OSS 에도 같은 내용)
├── keys/RPM-GPG-KEY-DBA              서명 공개키
├── repos/<저장소 ID>.repo            저장소별 .repo
├── repos/dba-release.rpm             저장소 등록 패키지 (모든 .repo + 공개키)
├── repos/alinux4/                    알리바바용 .repo·dba-release (OSS 주소)
├── status/index.html                 현황 페이지
└── windows/<저장소 ID>/              Windows 배포물 (MSI/zip + SHA256SUMS + LATEST,
                                      SQL Server 는 설치 ISO·패치 exe)
```

### 패키지 규칙 (모든 패키지 공통)

| 항목 | 규칙 |
| --- | --- |
| 이름 | 제품 이름 그대로 (`mysql`, `postgresql`, `mongodb` ...) |
| 버전 | `Epoch 2`, Release `N.DBA` (예: `mysql-2:8.4.13.1-10.DBA`) |
| 실행 파일 | `/opt/<제품>` + `/usr/local/bin` 링크 |
| 설정 | `/etc/<제품>/` — 고친 설정은 업데이트 때 보존, 새 기본값은 `.rpmnew` |
| 데이터·로그 | `/data/<제품>/` — 처음 설치할 때 생성, 패키지를 지워도 남음 |
| 서비스 | 처음 설치할 때 `systemctl enable` 만 (기동은 운영자가) |
| 업데이트 | DB 서버는 **재시작하지 않음** → 운영 절차로 재시작 |
| 메이저 변경 | 패키지 업데이트로 불가 (설치 단계에서 차단) |

### 저장소 목록 (Linux)

| 구분 | 저장소 ID | 패키지 | 기본 상태 |
| --- | --- | --- | --- |
| MySQL | mysql84 / mysql97 / mysql2610 | `mysql` | **꺼짐** (하나만 켬) |
| MySQL Shell | mysqlsh | `mysql-shell` | 켜짐 |
| XtraBackup | xtrabackup84 / xtrabackup97 | `percona-xtrabackup` | **꺼짐** (mysql 메이저에 맞는 것 하나만 켬) |
| binlog 백필 | pt-binlog-backfill0 | `pt-binlog-backfill` | 켜짐 |
| MongoDB | mongodb83 / mongodb90 | `mongodb` | **꺼짐** (하나만 켬) |
| MongoDB 도구 | mongosh2, mongodb-tools100 | `mongosh`, `mongodb-tools` | 켜짐 |
| PostgreSQL | postgresql19 | `postgresql` | 켜짐 |
| ClickHouse | clickhouse268 | `clickhouse` | 켜짐 |
| \*top 도구 | mysqltop0, postgresqltop0, mongodbtop0, mssqltop0, oracletop0 | `mysqltop` 등 | 켜짐 |
| dbaagent | dba-agent1, dba-controller1 | `dba-agent`, `dba-controller` | 켜짐 |
| 모니터링 | prometheus313, alertmanager0, grafana13 | `prometheus`, `alertmanager`, `grafana` | 켜짐 |
| 익스포터 | node-exporter1, mysqld-exporter0, postgres-exporter0, mongodb-exporter0, sql-exporter0 | 같은 이름 | 켜짐 |
| Datadog | datadog-agent7 | `datadog-agent` | 켜짐 |
| AWS 도구 | cloudwatch-agent1, aws-cli2 | `amazon-cloudwatch-agent`, `aws-cli-v2` | 켜짐 |
| 알리바바 도구 (alinux4) | aliyun-cli3, ossutil2 | `aliyun-cli`, `ossutil` | 켜짐 |

- 같은 패키지 이름을 주는 저장소(mysql·mongodb·xtrabackup)가 모두 켜져 있으면 yum 이 가장 높은 메이저를 골라 **의도하지 않은 메이저 업그레이드**가 일어날 수 있어 기본으로 꺼 둔다.
- 저장소는 **x86_64 만** 있다. ARM(Graviton) 서버에는 dba-release 가 설치되지 않는다.

## 2. 저장소 설정

### 2.1 저장소 등록 (권장: dba-release)

```bash
# AWS (Amazon Linux 2023)
yum install -y https://<버킷>.s3.<리전>.amazonaws.com/repos/dba-release.rpm

# 알리바바 (Alibaba Cloud Linux 4, OSS 내부 엔드포인트)
yum install -y https://<버킷>.oss-cn-hangzhou-internal.aliyuncs.com/repos/alinux4/dba-release.rpm
```

- 모든 `.repo` 와 서명 공개키(`RPM-GPG-KEY-DBA`)가 등록된다. `gpgcheck=1` 이라 서명이 맞지 않는 RPM 은 설치되지 않는다.
- 새 저장소가 생기면 `yum update dba-release` 로 받는다. `.repo` 는 noreplace 설정이라 **켜고 끈 상태는 유지**된다.
- 알리바바 저장소에는 현재 postgresql19, aliyun-cli3, ossutil2 가 있다.

### 2.2 MySQL·MongoDB 저장소 켜기

```bash
yum config-manager --set-enabled mysql84      # 쓸 메이저 하나만
yum repolist enabled | grep -E 'mysql|mongodb' # 켜진 저장소 확인
```

`yum config-manager` 가 없으면 `yum install -y dnf-plugins-core`.

### 2.3 저장소 하나만 쓸 때

```bash
curl -o /etc/yum.repos.d/mysql84.repo https://<버킷>.s3.<리전>.amazonaws.com/repos/mysql84.repo
yum install mysql     # 처음 설치 시 공개키를 확인 후 가져옴
```

### 2.4 S3 에 접속할 수 없는 서버

인터넷(NAT)도 S3 VPC 엔드포인트도 없는 서버. 근본 해결은 **VPC 에 S3 게이트웨이 엔드포인트**를 붙이는 것이다. 당장 설치해야 하면:

```bash
# 접속되는 곳에서 받기
curl -O https://<버킷>.s3.<리전>.amazonaws.com/keys/RPM-GPG-KEY-DBA
curl -O https://<버킷>.s3.<리전>.amazonaws.com/yum/al2023/x86_64/mysql84/<RPM 파일>

# 서버에서: 서명 확인 → 설치
rpm --import RPM-GPG-KEY-DBA
rpm -K mysql-*.rpm          # "digests signatures OK" 가 아니면 설치하지 않는다
yum --disablerepo='*' --disableplugin=release-notification localinstall ./mysql-*.rpm
```

- `localinstall` 은 로컬 RPM 서명을 확인하지 않으므로 `rpm -K` 를 **반드시 먼저** 실행한다.
- 서버에 없는 OS 패키지(예: `jemalloc`)가 필요하면 그 RPM 도 함께 복사해 같은 명령에 넣는다.
- 자세한 내용: [auto/README.md — S3 에 접속할 수 없는 서버](../auto/README.md#s3-에-접속할-수-없는-서버)

## 3. 설치

### 공통 순서

1. 설치: `yum install <패키지>`
2. 설정 확인: `/etc/<제품>/` (처음 기동 전에 정해야 하는 값이 있다 → 4장)
3. 기동: `systemctl start <서비스>` (부팅 자동 기동은 설치 때 등록됨)
4. 확인: `systemctl status <서비스>`, 로그는 `/data/<제품>/logs/`

### 3.1 MySQL (mysql84 / mysql97 / mysql2610)

```bash
yum config-manager --set-enabled mysql84
yum install mysql
vi /etc/mysql/my.cnf            # lower_case_table_names, innodb_page_size 는 첫 기동 전에 확정
systemctl start mysqld          # datadir 이 비어 있으면 자동 초기화
grep 'temporary password' /data/mysql/logs/error.log
mysql -uroot -p                 # 접속 후 ALTER USER 로 root 비밀번호 변경
```

| 항목 | 값 |
| --- | --- |
| 서비스 / 계정 | `mysqld` / `mysql` |
| 설정 | `/etc/mysql/my.cnf` (서비스 옵션은 `systemctl edit mysqld`) |
| 데이터 | `/data/mysql/{data,logs,binlog,tmp}` |
| 소켓 / 포트 | `/tmp/mysql.sock` / 3306 |
| 로그 | `/data/mysql/logs/{error.log, slowquery.log, audit.log}` |
| 메모리 할당자 | jemalloc (OS `jemalloc` 패키지 필요, 의존성으로 자동 설치) |
| 감사 플러그인 | server_audit 적재됨, 기록은 OFF (→ 5장) |

MySQL Shell: `yum install mysql-shell` → `mysqlsh` (8.4·9.7 서버 공용).

XtraBackup (Percona): 서버의 mysql 과 같은 메이저 저장소를 켜고 설치합니다. 8.4 는 MySQL 8.4 만, 9.7 은 MySQL 9.7 만 백업합니다.

```bash
yum config-manager --set-enabled xtrabackup84     # MySQL 9.7 서버는 xtrabackup97
yum install percona-xtrabackup
xtrabackup --backup  --target-dir=/data/backup/full    # 접속·datadir 은 /etc/mysql/my.cnf 에서 읽음
xtrabackup --prepare --target-dir=/data/backup/full
```

명령어는 `/usr/local/bin`의 `xtrabackup`, `xbstream`, `xbcrypt`, `xbcloud` 입니다. 압축 백업 해제(`--decompress`)에 쓰는 `zstd` 는 의존성으로 설치됩니다.

pt-binlog-backfill (Percona-Lab): failover·blue/green 전환 뒤 원본 binlog 의 행 변경 중 고른 테이블·종류(삭제 / 입력·수정)만 다른 서버에 다시 적용합니다.

```bash
yum install pt-binlog-backfill
pt-binlog-backfill prepare <binlog...> --start-file F --start-position P -o job --deletes db.t --insupd db.t
pt-binlog-backfill apply job/deletes --target S=/tmp/mysql.sock,u=root          # dry run
pt-binlog-backfill apply job/deletes --execute --target ...                      # 실제 적용
pt-binlog-backfill verify <binlog...> --include db.t --target ...
```

- binlog 를 읽을 때 `mysqlbinlog`(사내 mysql 패키지)가 필요합니다.
- 데이터를 바꾸는 것은 `apply --execute` 뿐이고 그 밖의 명령은 읽기 전용입니다. binlog 를 쓴 원본 서버(같은 server_id)에는 적용을 거부하고,
  이미 적용한 파일은 기록(`--log-dir`)을 보고 다시 적용하지 않습니다 (`--resume` 으로 이어서).
- 원본 저장소에 라이선스 표기가 없어 사내 저장소에만 둡니다.

### 3.2 PostgreSQL (postgresql19)

```bash
yum install postgresql
systemctl start postgresql      # data_directory 가 비어 있으면 initdb 자동 실행 (UTF8, C.UTF-8, data checksums)
sudo -u postgres psql           # 로컬 소켓은 peer 인증
```

| 항목 | 값 |
| --- | --- |
| 서비스 / 계정 | `postgresql` / `postgres` |
| 설정 | `/etc/postgresql/postgresql.conf`, `pg_hba.conf`, `pg_ident.conf`, `pg_hosts.conf`, 추가 설정 `/etc/postgresql/conf.d/*.conf` |
| 데이터 | `/data/postgresql/data` (0700) |
| 로그 | `/data/postgresql/logs/postgresql-<요일>.log` (요일별, 7일 순환) |
| 포트 | 5432, 기본은 **localhost 만** |
| 확장 | `pg_stat_statements` 미리 적재 (`CREATE EXTENSION pg_stat_statements;` 로 사용) |

- 인코딩·로캘·체크섬을 바꾸려면 **첫 기동 전에** `systemctl edit postgresql` 에서 `PGSETUP_INITDB_OPTIONS` 를 지정한다.

### 3.3 MongoDB (mongodb83 / mongodb90)

```bash
yum config-manager --set-enabled mongodb90
yum install mongodb mongosh
vi /etc/mongodb/mongod.conf     # bindIp, replSetName 확인
systemctl start mongod
mongosh                         # 서버 안에서(localhost) 접속
  rs.initiate({_id: "rs0", members: [{_id: 0, host: "<서버 IP>:27017"}]})
  use admin
  db.createUser({user: "admin", pwd: passwordPrompt(), roles: ["root"]})
```

- 기본 설정은 **replica set(rs0) + keyFile + 인증**. 1대만 써도 `rs.initiate` 전에는 쓰기가 안 된다.
- 첫 계정은 localhost 에서만 만들 수 있다 (localhost exception).
- 복제 멤버는 **첫 멤버의 `/etc/mongodb/keyfile` 을 복사**해 모두 같은 키를 쓴다 (설치 때 서버마다 임의 생성됨, 0400 mongodb).
- 데이터 `/data/mongodb/data`, 로그 `/data/mongodb/logs/mongod.log`, 포트 27017(기본 127.0.0.1).
- 백업 도구: `yum install mongodb-tools` (mongodump/mongorestore).

### 3.4 ClickHouse (clickhouse268)

```bash
yum install clickhouse
# default 사용자 비밀번호 (패키지에는 넣지 않음)
PW='...'; H=$(echo -n "$PW" | sha256sum | cut -d' ' -f1)
printf '<clickhouse><users><default><password remove="1"/><password_sha256_hex>%s</password_sha256_hex></default></users></clickhouse>\n' "$H" \
  > /etc/clickhouse-server/users.d/default-password.xml
chown root:clickhouse /etc/clickhouse-server/users.d/default-password.xml
chmod 640 /etc/clickhouse-server/users.d/default-password.xml
systemctl start clickhouse-server
clickhouse-client --password
```

- 벤더 `config.xml`·`users.xml` 은 **직접 고치지 않는다**. 운영 설정은 `config.d/`, `users.d/` 에 파일을 추가한다.
- `default` 사용자는 로컬 접속만 허용 (`users.d/dba-users.xml`). 원격 접속 사용자는 `CREATE USER ... HOST IP '...'` 로 따로 만든다.
- 외부 접속: `config.d/listen.xml` 에 `<clickhouse><listen_host>0.0.0.0</listen_host></clickhouse>`.
- 포트 9000(native), 8123(HTTP). 데이터 `/data/clickhouse`.

### 3.5 모니터링·익스포터

| 패키지 | 서비스 | 포트 | 설정 |
| --- | --- | --- | --- |
| node-exporter | `node_exporter` | 9100 | `/etc/node-exporter/node-exporter.env` |
| mysqld-exporter | `mysqld_exporter` | 9104 | `/etc/mysqld-exporter/my.cnf` (0640, 예시 비밀번호를 바꿀 것) |
| postgres-exporter | `postgres_exporter` | 9187 | `/etc/postgres-exporter/postgres-exporter.env` (`DATA_SOURCE_NAME`) |
| mongodb-exporter | `mongodb_exporter` | 9216 | `/etc/mongodb-exporter/mongodb-exporter.env` (`MONGODB_URI`) |
| sql-exporter | `sql_exporter` | 9399 | `/etc/sql-exporter/sql_exporter.yml` |
| prometheus | `prometheus` | 9090 | `/etc/prometheus/prometheus.yml`, 데이터 `/data/prometheus` |
| alertmanager | `alertmanager` | 9093 | `/etc/alertmanager/alertmanager.yml` (0640) |
| grafana | `grafana-server` | 3000 | `/etc/grafana/grafana.ini`, 데이터 `/data/grafana` |

- 익스포터는 업데이트 때 **실행 중이면 자동 재시작**한다. prometheus·alertmanager·grafana 는 재시작하지 않는다.
- datadog-agent 는 벤더 설치 방식을 그대로 따른다. API 키(`datadog.yaml`)는 패키지에 없으므로 직접 넣는다.

### 3.6 Windows 서버

S3 `windows/<저장소 ID>/` 에서 받아 SHA256(과 벤더 코드 서명)을 확인한 뒤 설치한다. 업데이트도 같은 명령을 다시 실행한다.

| 저장소 | 설치 스크립트 |
| --- | --- |
| datadog-agent7 | `install-datadog-agent.ps1 -RepoUrl <주소>` (최초 설치는 API 키 필요) |
| mongosh2, mongodb-tools100 | `install-mongodb-msi.ps1 -Repo <저장소 ID> -RepoUrl <주소>` |
| mysqltop0 등 \*top 5종 | `install-dbtop.ps1 -Repo <저장소 ID> -RepoUrl <주소>` |
| windows-exporter0 | `install-windows-exporter.ps1 -RepoUrl <주소> [-Collectors ...] [-Firewall]` (포트 9182) |
| sql-exporter0 | `install-sql-exporter.ps1 -RepoUrl <주소>` (포트 9399) |
| mssql2019, mssql2022 | `install-mssql.ps1 -RepoUrl <주소> -Edition Standard\|Developer` → [3.7](#37-sql-server-windows) |
| aws-cli2, cloudwatch-agent1 | `install-aws-msi.ps1 -Repo <저장소 ID> -RepoUrl <주소> [-ConfigFile <CloudWatch 설정 JSON>]` → [3.8](#38-클라우드-도구-aws-알리바바) |
| aliyun-cli3, ossutil2 | `install-alibaba-cli.ps1 -Repo <저장소 ID> -RepoUrl <주소>` (`C:\Program Files\DBA\<도구>`, 시스템 PATH) |

`<주소>` = `https://<버킷>.s3.<리전>.amazonaws.com/windows/<저장소 ID>`

### 3.7 SQL Server (Windows)

S3 `windows/mssql2019`·`windows/mssql2022` 의 설치 ISO 로 무인 설치하고, `windows/<저장소 ID>-patch` 의 최신 CU 를 함께 적용한다.
Windows Server 에 **관리자 PowerShell** 로 실행하고, 서버마다 인스턴스 하나를 둔다.

```powershell
iwr https://<버킷>.s3.<리전>.amazonaws.com/windows/mssql2022/install-mssql.ps1 -OutFile install-mssql.ps1
.\install-mssql.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mssql2022 -Edition Standard -DryRun   # 받기·검증·구성 파일까지
.\install-mssql.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mssql2022 -Edition Standard -Firewall
```

| 항목 | 사내 표준 (옵션) |
| --- | --- |
| 에디션 | Standard (볼륨 라이선스 ISO, 운영) / Developer (개발·시험 전용) |
| 데이터·로그·tempdb·백업 | `D:\MSSQL\{Data,Log,TempDB,Backup}` (`-Root`) |
| 정렬 | `SQL_Latin1_General_CP1_CI_AS` (`-Collation`) |
| 인증 | 혼합 모드, sysadmin = `BUILTIN\Administrators` |
| 포트 | TCP 1433 고정 (`-Port`), 명명된 파이프·SQL Browser 끔, `-Firewall` 이면 방화벽 허용 |
| 메모리·tempdb | 최대 메모리 = 전체 − max(4GB, 10%), tempdb 파일 수 = min(8, CPU) |
| 패치 | 적용 가능한 최신 CU (`-PatchKind GDR`: GDR 경로, `-NoPatch`: 미디어 빌드 그대로) |

- sa 초기 비밀번호는 무작위로 만들어 `C:\ProgramData\DBA\mssql\sa-initial.txt`(관리자만 읽기)에 남는다. dba-agent 등록 뒤 바꾸거나 sa 를 끈다.
- 설치 뒤 에디션·빌드·포트와 함께 `sqlcmd`(`...\Client SDK\ODBC\170\Tools\Binn`)로 Windows 인증 접속을 확인한다.
  설치한 PowerShell 창은 설치 전 PATH 라 `sqlcmd` 를 찾지 못하므로 **새 창**에서 쓴다.
- 설치 뒤 패치는 dba-agent(`mssql_patch`)가 `windows/<저장소 ID>-patch` 에서 받아 적용한다.

### 3.8 클라우드 도구 (AWS, 알리바바)

CloudWatch agent 는 공식 RPM 을 그대로 옮기고 이름·버전 규칙만 바꾼 패키지입니다.

```bash
yum install amazon-cloudwatch-agent
# 설정 JSON 작성 (마법사: /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-config-wizard)
amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s -c file:/etc/cwagent/config.json   # 검증 → 적용 → 시작
amazon-cloudwatch-agent-ctl -a status
```

- EC2 인스턴스 역할에 `CloudWatchAgentServerPolicy` 가 있어야 지표·로그가 올라간다. 패키지에는 설정·자격 증명이 없다.
- 적용한 설정(`/opt/aws/amazon-cloudwatch-agent/etc/`)은 패키지 파일이 아니라 업데이트·삭제 때도 남는다. 업데이트 때 실행 중이면 공식 스크립트가 다시 시작한다.
- 버전은 공식 `1.300075.0b2061` 을 RPM `1.300075.0.2061` 로 적는다. 공개된 버전이 최신 하나뿐이라 특정 과거 버전 설치는 S3 에 남은 것만 가능하다.
- AL2023 기본 저장소의 같은 이름 패키지보다 Epoch 2 로 우선한다.

```bash
yum install aws-cli-v2
aws --version
```

- AWS CLI v2 공식 설치본(Python 내장)을 `/opt/aws-cli` 에 두고 `/usr/local/bin/aws` 로 연결한다. bash 자동완성은 새 로그인부터 동작한다.
- AL2023 기본 `awscli-2`(`/usr/bin/aws`)와 함께 설치되며 PATH 에서 `/usr/local/bin/aws` 가 먼저 쓰인다. 패키지 이름이 `aws-cli` 가 아닌 것은 `awscli-2` 가 그 이름을 대체(Obsoletes)하기 때문이다. `sudo aws` 는 secure_path 에 따라 `/usr/bin/aws` 가 될 수 있으니 `sudo /usr/local/bin/aws` 로 쓴다.
- 새 버전이 거의 매일 나오므로 자동 배포는 마지막 배포 뒤 30일이 지나야 새 버전을 올린다.

알리바바 서버(alinux4)에는 Aliyun CLI 와 ossutil 을 둡니다.

```bash
yum install aliyun-cli ossutil
aliyun version; ossutil version
```

- `aliyun` 은 `/usr/local/bin/aliyun`. alinux4 OS 저장소의 `aliyun-cli`(3.0.x)와 이름이 같아 사내 패키지(Epoch 2)로 바뀐다. 이 역시 30일 간격으로 새 버전을 올린다.
- `ossutil` 은 2.x(`/usr/local/bin/ossutil`). 자체 업데이트(`ossutil update`)는 쓰지 않고 yum 으로 올린다.
  공식 문서에 최신 버전의 SHA256 만 실려 있어, 새 버전은 체크섬을 기록(`packages/alibaba/ossutil2/ossutil-SHA256SUMS`)한 뒤에 배포된다.
- 자격 증명(`~/.aliyun/config.json`, `~/.ossutilconfig`)은 패키지에 없다. ECS 에서는 RAM 역할(`--mode EcsRamRole`)을 권장한다.
- Windows 서버용은 [3.6](#36-windows-서버) 표의 설치 스크립트를 쓴다.

## 4. 설정 파일

### 4.1 공통 원칙

- 설정 파일은 **noreplace**: 고친 파일은 업데이트 때 그대로 두고, 새 기본값은 `<파일>.rpmnew` 로 남긴다. 업데이트 후 `.rpmnew` 를 비교해 필요한 것만 반영한다.
- 패키지를 지우면 고친 설정은 `.rpmsave` 로 남는다.
- systemd 서비스 옵션은 유닛 파일이 아니라 `systemctl edit <서비스>` 로 바꾼다.

```bash
find /etc -name '*.rpmnew'                         # 새 기본값 파일 찾기
diff /etc/mysql/my.cnf /etc/mysql/my.cnf.rpmnew    # 비교 후 필요한 것만 반영, 다 보면 .rpmnew 삭제
```

### 4.2 MySQL my.cnf 주요 값

전체 값과 MySQL 기본값은 [packages/mysql/common/my.cnf](../packages/mysql/common/my.cnf) 의 주석에 있다.

| 구분 | 값 | 주의 |
| --- | --- | --- |
| **초기화 전용** | `lower_case_table_names=0`, `innodb_page_size=16K` | 첫 기동 후 바꾸면 **서버가 기동하지 않는다** |
| 버퍼 풀·redo | `innodb_dedicated_server=ON` (자동) | 메모리 4GB 초과 시 75%, redo = CPU/2 GB. 직접 정하려면 주석 해제 |
| 커넥션 | `max_connections=300` |  |
| 플러시 | `innodb_flush_log_at_trx_commit=2`, `innodb_doublewrite=OFF` | 장애 시 최대 1초 유실 감수. 유실이 안 되는 DB 는 `1` / `ON` 으로 |
| IO | `innodb_io_capacity=1500`, `_max=2500` | gp3 3000 IOPS 기준, 디스크에 맞출 것 |
| binlog | `disable_log_bin` (꺼짐) | 복제·시점 복구가 필요하면 `disable_log_bin` 을 지우고 `log_bin` 주석 해제 |
| GTID | `gtid_mode=ON`, `enforce_gtid_consistency=ON` |  |
| 복제 | `server_id=1` | 복제 구성 시 서버마다 다르게 |
| 슬로우 쿼리 | `slow_query_log=ON`, `long_query_time=2` |  |
| 문자셋 | `utf8mb4` / `utf8mb4_0900_ai_ci`, 메시지 `ko_KR` |  |
| 타임아웃 | `lock_wait_timeout=60`, `innodb_lock_wait_timeout=60` |  |

적용 값 확인: `SELECT @@innodb_buffer_pool_size/1024/1024/1024 AS bp_gb, @@innodb_redo_log_capacity/1024/1024 AS redo_mb;`

### 4.3 PostgreSQL postgresql.conf 주요 값

전체 값은 [packages/postgresql/postgresql19/postgresql.conf](../packages/postgresql/postgresql19/postgresql.conf).

| 항목 | 값 | 비고 |
| --- | --- | --- |
| `listen_addresses` | `localhost` | 외부 접속은 `conf.d/` 에 넣고 `pg_hba.conf` 에 허용 대역 추가 |
| `max_connections` | 200 | 재시작 필요 |
| `shared_buffers` | 128MB | 서버 메모리에 맞춰 올릴 것 (보통 25%), 재시작 필요 |
| `password_encryption` | `scram-sha-256` |  |
| `log_line_prefix` | `'%t:%r:%u@%d:[%p]: '` | 시각:클라이언트(호스트(포트)):사용자@DB:[PID] — **pgBadger 형식** |
| `log_min_duration_statement` | 1000 (ms) | 1초 이상 쿼리 기록 |
| `log_checkpoints`, `log_lock_waits` | on |  |
| `timezone`, `log_timezone` | `Asia/Seoul` |  |

- 서버별 값은 `postgresql.conf` 를 직접 고치기보다 `/etc/postgresql/conf.d/<이름>.conf` 에 넣는 것을 권장한다 (패키지 기본값과 비교가 쉬움).
- 반영: 대부분 `systemctl reload postgresql`, `shared_buffers`·`max_connections`·`listen_addresses` 등은 `restart`.
- pgBadger 분석 시: `pgbadger --prefix '%t:%r:%u@%d:[%p]: ' /data/postgresql/logs/postgresql-*.log`

외부 접속 예:

```bash
cat > /etc/postgresql/conf.d/listen.conf <<'EOF'
listen_addresses = '*'
EOF
echo "host  all  all  10.0.0.0/8  scram-sha-256" >> /etc/postgresql/pg_hba.conf
systemctl restart postgresql
```

## 5. MySQL 감사 플러그인 (server_audit)

mysql84·mysql97 패키지에 포함된 사내 감사 로그 플러그인. 로그 형식·변수는 AWS RDS 의 MARIADB_AUDIT_PLUGIN 과 같다. 현재 플러그인 버전 **0.7.0**.
설정은 [packages/mysql/common/server_audit.cnf](../packages/mysql/common/server_audit.cnf) 가 my.cnf 끝에 덧붙는다.

### 5.1 기본 상태

- 플러그인은 항상 적재된다 (`FORCE_PLUS_PERMANENT`: 적재 실패 시 서버가 기동하지 않고, `UNINSTALL PLUGIN` 불가).
- 기록은 **꺼져 있다** (`server_audit_logging=OFF`), 이벤트 기본값은 `CONNECT`.
- 로그 파일 `/data/mysql/logs/audit.log`, 100MB 마다 순환, 9개 보관 (최대 약 1GB).

### 5.2 켜기·끄기

```sql
SET GLOBAL server_audit_events  = 'CONNECT,QUERY_DDL,QUERY_DCL';
SET GLOBAL server_audit_logging = ON;          -- 재기동 불필요
SHOW GLOBAL VARIABLES LIKE 'server_audit%';
SHOW GLOBAL STATUS    LIKE 'Server_audit%';
```

재기동 후에도 유지하려면 `/etc/mysql/my.cnf` 의 `loose-server_audit_logging`, `loose-server_audit_events` 값도 바꾼다.
`write_strategy`, `buffer_size`, `file_mode` 는 재기동해야 바뀐다.

### 5.3 이벤트 옵션 (`server_audit_events`, 쉼표 구분)

| 값 | 기록 대상 |
| --- | --- |
| `CONNECT` | 접속·종료·접속 실패 |
| `QUERY` | 모든 쿼리 (종류와 관계없이) |
| `QUERY_DDL` | CREATE / ALTER / DROP / RENAME / TRUNCATE 등 |
| `QUERY_DML` | SELECT, INSERT, UPDATE, DELETE, REPLACE 등 (**SELECT 포함**) |
| `QUERY_DML_NO_SELECT` | QUERY_DML 에서 SELECT 를 뺀 것 (데이터 변경만) |
| `QUERY_DML_SELECT` | SELECT 만 (0.6.0 부터) |
| `QUERY_DCL` | GRANT / REVOKE / CREATE USER / SET PASSWORD 등 |
| `QUERY_SYNTAX_ERROR` | 구문 오류(오류 1064·1149)로 실패한 문장, 종류와 관계없이 (0.7.0 부터) |

- 구문 오류 문장은 서버가 문장 종류를 알 수 없어 `QUERY_DDL`·`QUERY_DCL` 등으로는 대부분 기록되지 않는다. 오타·SQL 주입 시도까지 보려면 `QUERY_SYNTAX_ERROR` 를 함께 넣는다.
- 테이블 없음(1146)·권한 없음 같은 **실행 오류**는 해당 종류 이벤트로 기록되고, 마지막 필드(retcode)에 오류 코드가 남는다.
- 사용 예:
  - 계정·스키마 변경 감사: `CONNECT,QUERY_DDL,QUERY_DCL,QUERY_SYNTAX_ERROR`
  - 데이터 변경 추적: `CONNECT,QUERY_DML_NO_SELECT`
  - 전체 기록(부하 주의): `CONNECT,QUERY`
- 모니터링·백업 계정은 제외: `SET GLOBAL server_audit_excl_users = 'monitor,backup';`

### 5.4 로그 형식

```
timestamp,serverhost,username,host,connectionid,queryid,operation,database,object,retcode
20261127 05:12:19,db-prod-01,app,10.0.0.5,15,0,CONNECT,shop,,0
20261127 05:12:20,db-prod-01,app,10.0.0.5,18,29,QUERY,shop,'SELECT * FROM no_such_table',1146
```

- 비밀번호(`IDENTIFIED BY` 등)는 `*****` 로 가려진다.
- 플러그인 소스·변수 전체: <https://github.com/bylee5/mysql-server-audit>

## 6. 업그레이드와 롤백

### 6.1 같은 메이저 업데이트

```bash
yum check-update mysql                 # 새 버전 확인
yum update mysql                       # 파일만 교체, 실행 중인 서버는 재시작하지 않음
systemctl restart mysqld               # 운영 절차(점검 시간, 복제 순서)에 맞춰 재시작
```

| 제품 | 업데이트 후 |
| --- | --- |
| mysql, postgresql, mongodb, clickhouse | 재시작하지 않음 → `systemctl restart <서비스>` 직접 |
| prometheus, alertmanager, grafana | 재시작하지 않음 |
| 익스포터, dba-agent, dba-controller | 실행 중이면 자동 재시작 |
| \*top 도구 | 서비스 없음 (다음 실행부터 새 버전) |

- 복제 구성은 **복제본부터** 업데이트·재시작하고 마지막에 소스(primary)를 한다.
- 업데이트 후 `.rpmnew` 가 생겼는지 확인한다 (4.1).
- `enable/disable` 상태는 업데이트가 바꾸지 않는다.

### 6.2 특정 버전 설치·고정

```bash
yum --showduplicates list mysql                    # 저장소에 있는 모든 버전
yum install mysql-2:8.4.13.1-9.DBA                 # 특정 버전
yum update --exclude=mysql                         # 이번 업데이트에서 제외
```

계속 고정하려면 `/etc/yum.repos.d/mysql84.repo` 의 해당 저장소에 `exclude=mysql` 을 넣거나 저장소를 끈다.

### 6.3 롤백

옛 버전 RPM 은 저장소에서 지우지 않으므로 `yum downgrade` 로 되돌릴 수 있다.
(보관 정책 정리를 켜면 패키지마다 최근 5개 버전만 남는다. 기본은 꺼짐 — [auto/README.md — 보관 정책](../auto/README.md#보관-정책-prune))

```bash
yum downgrade mysql-2:8.4.13.1-9.DBA
systemctl restart mysqld
```

- 같은 버전의 Release 만 다른 경우(예: 감사 플러그인만 바뀐 재빌드)는 데이터 형식이 같아 안전하다.
- 패치 버전을 내리는 경우는 해당 제품의 다운그레이드 지원 여부를 릴리스 노트에서 먼저 확인하고, **백업 후** 진행한다.

### 6.4 메이저 업그레이드

패키지 업데이트로 하지 않는다. 다른 메이저가 설치된 서버에서 `yum update` 를 하면 아래처럼 설치가 중단된다.

```
ERROR: 설치된 mysql 8.4.x 을(를) 9.7.x 로 업그레이드할 수 없습니다.
```

절차: 새 서버에 새 메이저 설치 → 데이터 이전(복제·덤프, PostgreSQL 은 pg_upgrade, MongoDB 는 FCV 절차) → 전환.

## 7. 모니터링 도구

### 7.1 \*top 도구 (dbtop)

| 도구 | 대상 | 설정 |
| --- | --- | --- |
| `mysqltop` | MySQL / MariaDB | `/etc/mysqltop/mysqltop.ini` |
| `postgresqltop` | PostgreSQL | `/etc/postgresqltop/postgresqltop.ini` |
| `mongodbtop` | MongoDB | `/etc/mongodbtop/mongodbtop.ini` |
| `mssqltop` | SQL Server | `/etc/mssqltop/mssqltop.ini` |
| `oracletop` | Oracle 19c 이상 (CDB/PDB), Oracle Client 불필요 | `/etc/oracletop/oracletop.ini` |

- Go 실행 파일 하나라 Python·DB 클라이언트 라이브러리가 필요 없다.
- 설정 우선순위: `--config` > 환경 변수 `<도구>_CONFIG` > `~/.<도구>.ini` > `/etc/<도구>/<도구>.ini`
- **비밀번호는 설정 파일에 쓰지 않는다** (password 키가 있으면 오류). 환경 변수 `<도구>_PASSWORD_<서버이름>`, `password_env`, 실행 시 입력 등으로 넘긴다.
- 서버 목록 확인: `mysqltop --list`, 전체 예시: `/opt/<도구>/<도구>.ini.example`

mysqltop 설정 예:

```ini
[defaults]
user = monitor            ; PROCESS, REPLICATION CLIENT, performance_schema SELECT 권한
default = prod

[server:prod-db1]
server = db1:3306
groups = prod
expand = yes              ; 복제본 / Group Replication 멤버도 함께
```

### 7.2 dbaagent (dba-agent / dba-controller)

DB 서버의 agent 가 관리 서버의 controller 에 mTLS 로 등록하고 작업을 받아 실행한다. 소스: <https://github.com/bylee5/dbaagent>

**관리 서버 (controller)**

```bash
yum install dba-controller
vi /etc/dba-controller/controller.yaml     # 메타데이터 DB(MySQL) 등, root:dba-controller 0640
systemctl start dba-controller             # 설치 때 enable 만 됨, 설정 후 직접 기동
usermod -aG dba-operators <운영자 계정>     # dbactl 소켓 사용 권한
dbactl whoami
```

- master key `/etc/dba-controller/keys/` 는 패키지를 지워도 남는다. **이 키가 없으면 보관된 비밀번호를 읽을 수 없으므로 별도 백업한다.**

**DB 서버 (agent)**

```bash
yum install dba-agent
# 관리 서버에서 토큰 발급
dbactl agent token --host <서버 이름> --env <prod|stg|dev>
# 출력된 5줄(controller_url, env, hostname, ca_fingerprint, bootstrap_token)을
# /etc/dba-agent/agent.yaml 의 같은 키 자리에 넣는다 (파일 권한 0600 유지)
systemctl start dba-agent
# 관리 서버에서 확인
dbactl agent list          # <서버 이름>  <env>  online
```

- 토큰을 넣기 전에 재부팅하면 agent 가 경고를 남기며 계속 재시도한다 (정상).
- 상태 파일 `/var/lib/dba-agent`. 업데이트 때 실행 중이면 자동 재시작한다.

### 7.3 Prometheus·Grafana

- 익스포터 포트는 3.5 표 참고. prometheus.yml 에 `scrape_configs` 로 대상을 추가하고 `systemctl reload prometheus` (또는 restart).
- 익스포터 접속 정보 파일에는 예시 비밀번호만 들어 있다. 모니터링 전용 계정을 만들어 바꾼다.

## 8. 현황 페이지

주소: `https://<버킷>.s3.<리전>.amazonaws.com/status/index.html` (저장소와 같은 접근 범위, 읽기 전용, 매일 03:00 KST 자동 배포 후 갱신)

![현황 페이지 화면](images/status-page.png)

*현황 페이지 화면 (예시 데이터, 2026-12-31 기준 — 지금 버전과 다름)*

| 표시 | 뜻 |
| --- | --- |
| 최신 | S3 최신 = 벤더 최신 |
| 새 버전 | 벤더에 새 버전이 있음 (다음 자동 배포 대상) |
| 대기 | 배포 간격 대기 중 (ClickHouse·AWS CLI·Aliyun CLI: 마지막 배포 후 30일) |
| 보류 | 빌드 서버에서 배포를 멈춤 (hold) |
| 오류 | 빌드·검사 실패 → S3 는 바뀌지 않음 |
| 수동 | 자동 배포 대상이 아님 (예: mysql2610) |

- OS 마다 표가 따로 있다 (Amazon Linux 2023, Alibaba Cloud Linux 4). 위쪽 숫자는 전체 합계.
- 저장소별 최신 버전·올린 날짜, 보관 버전 수·용량, 기본 켜짐/꺼짐, Windows 배포물, 최근 배포 기록, 설치 방법을 보여 준다.
- 기본 OS(al2023)만 표시한다. 알리바바(alinux4)는 표시하지 않는다.
- 배포 보류·재배포 같은 조작은 페이지가 아니라 빌드 서버에서 한다 ([auto/README.md — 운영](../auto/README.md#운영)).

## 9. 트러블슈팅·FAQ

| 증상 | 원인 / 조치 |
| --- | --- |
| `yum install` 이 `Curl error (28): Timeout ... s3...amazonaws.com` | 서버가 S3 에 접속 못 함 → S3 게이트웨이 엔드포인트, 당장은 2.4 의 localinstall |
| 설치 후 30초쯤 멈췄다가 `releasemd.xml` 오류 | 위와 같은 원인. 설치는 끝난 상태. `/etc/dnf/plugins/release-notification.conf` 에 `enabled=0` |
| 처음 설치 시 `[sss_cache] ... DB version too old` | OS(SSSD) 경고. 계정은 정상 생성됨 (`id mysql` 로 확인) |
| ARM 서버에서 dba-release 설치 중단 | 저장소가 x86_64 만 있음 (의도된 차단) |
| `yum install mysql` → 패키지 없음 | mysql 저장소가 꺼져 있음 → `yum config-manager --set-enabled mysql84` |
| `yum update` 가 `업그레이드할 수 없습니다` 로 중단 | 다른 메이저 저장소를 켰음 → 원래 메이저 저장소만 켜기 (6.4) |
| 서명 오류 (`GPG check FAILED`) | 공개키 미등록/변경 → `yum reinstall dba-release` 또는 `rpm --import RPM-GPG-KEY-DBA`. 서명 확인을 끄지 말 것 |
| mysqld 첫 기동 후 root 비밀번호를 모름 | `grep 'temporary password' /data/mysql/logs/error.log` |
| my.cnf 수정 후 mysqld 기동 실패 | `lower_case_table_names`·`innodb_page_size` 를 바꾸지 않았는지 확인. `error.log`, `journalctl -u mysqld` |
| mysqld 가 server_audit 때문에 기동 안 됨 | `FORCE_PLUS_PERMANENT` 라 플러그인 적재 실패 = 기동 실패. 파일 경로 `/data/mysql/logs` 권한(mysql) 확인 |
| 감사 로그가 안 남음 | `server_audit_logging` 이 OFF 이거나 이벤트에 해당 종류가 없음. `SHOW GLOBAL VARIABLES LIKE 'server_audit%'` |
| PostgreSQL 기동 실패: 데이터 디렉터리 권한 | `/data/postgresql/data` 는 0700(또는 0750) postgres 소유여야 함 |
| PostgreSQL 외부 접속 안 됨 | `listen_addresses` 기본 localhost, `pg_hba.conf` 허용 대역 확인 |
| MongoDB 에 쓰기 안 됨 (`NotWritablePrimary`) | `rs.initiate()` 를 하지 않음 (3.3) |
| ClickHouse 원격 접속 안 됨 | `listen_host` 기본 localhost, `default` 는 로컬 전용 → 원격용 사용자 생성 |
| 업데이트했는데 버전이 그대로 (`SELECT VERSION()`) | DB 서비스는 업데이트 때 재시작하지 않음 → `systemctl restart` |
| 설정을 고쳤는데 업데이트 후 새 옵션이 없음 | 새 기본값은 `.rpmnew` 에 있음 → 비교 후 반영 |
| dba-agent 가 online 이 안 됨 | `agent.yaml` 의 5줄, 토큰 만료 여부, controller 방화벽 확인. `journalctl -u dba-agent` |
| `dbactl` 권한 오류 | 운영자 계정이 `dba-operators` 그룹인지 확인 (재로그인 필요) |
| SQL Server 설치 직후 `sqlcmd` 를 찾지 못함 | 설치한 창은 설치 전 PATH → 새 PowerShell 창을 열거나 전체 경로(`...\Client SDK\ODBC\170\Tools\Binn\SQLCMD.EXE`)로 실행 |
| `sudo aws` 가 다른 버전으로 실행됨 | secure_path 에 `/usr/local/bin` 이 없으면 OS 의 `/usr/bin/aws` → `sudo /usr/local/bin/aws` |

**FAQ**

- **한 서버에 MySQL 8.4 와 9.7 을 같이 설치할 수 있나?** 아니다. 패키지 이름이 같아 제품당 한 버전만 설치된다.
- **패키지를 지우면 데이터도 지워지나?** 아니다. `/data/<제품>/` 와 고친 설정(`.rpmsave`)은 남는다. 삭제 시 서비스는 중지·disable 된다.
- **새 버전은 언제 올라오나?** 매일 03:00(KST) 자동 확인 후 검사를 통과하면 올라온다. 현황 페이지에서 확인한다.
