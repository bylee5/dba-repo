# percona-xtrabackup: Percona XtraBackup 9.7 generic tarball → 사내 RPM
#
#   이름     : percona-xtrabackup  (메이저가 달라도 같은 이름: xtrabackup84, xtrabackup97 저장소)
#   Epoch    : 2      → 사내 패키지 규칙 (mysql 과 동일)
#   Version  : Percona 버전 X.Y.Z-N 을 X.Y.Z.N 으로 (예: 9.7.2.3 = Percona 9.7.2-3). RPM 버전에는 '-' 를 쓸 수 없음
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : xtrabackup97  — MySQL 9.7 서버용 (XtraBackup 은 서버와 같은 메이저를 써야 함:
#              8.4 는 MySQL 8.4 만, 9.7 은 MySQL 9.7 만 백업). 패키지 이름이 같은 저장소가 여럿이라
#              dba-release 는 기본으로 꺼 두고, 서버의 mysql 메이저에 맞는 것 하나만 켠다.
#
# 구성
#   바이너리 : /opt/percona-xtrabackup          (경로에 버전 없음, 업그레이드 시 제자리 교체)
#              bin/          xtrabackup, xbstream, xbcrypt, xbcloud, xbcloud_osenv
#              lib/private/  번들 라이브러리 (실행 파일 RPATH $ORIGIN/../lib/private)
#              lib/plugin/   keyring 컴포넌트 (file, kmip, kms, vault)
#              man/man1/     xtrabackup, xbstream, xbcrypt
#   명령어   : /usr/local/bin/<위 5개>          (패키지가 링크를 직접 소유)
#   담지 않음: MySQL 테스트 묶음, 정적 라이브러리(.a)·헤더, 디버그 플러그인, MySQL 서버 man 페이지
#   OS 의존성: systemd-libs(libsystemd), libev(xbcloud), libcurl 등 — 자동 의존성으로 설치, zstd 명령(--decompress)은 Requires
#   사내 mysql 패키지의 /etc/mysql/my.cnf 를 기본으로 읽으므로(datadir, socket) 옵션 없이 백업 가능:
#     xtrabackup --backup --target-dir=/data/backup/full
#
# 원본: "-minimal" tarball (디버그 심볼 제외), glibc 2.34 (AL2023·Alibaba Cloud Linux 4 = glibc 2.34)
#   체크섬: Percona 가 함께 올린 <tarball>.sha256sum 으로 확인 (build-rpm.sh source_checksum)
#
# 빌드:
#   sh build-rpm.sh packages/percona/xtrabackup97/xtrabackup97.spec al2023
#   sh build-rpm.sh packages/percona/xtrabackup97/xtrabackup97.spec al2023 --define "xb_ver 9.7.2.3"
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?xb_ver:%global xb_ver 9.7.2.3}
%{!?rel:%global rel 1}
%global major      9.7
%global glibc      2.34
%global prefix_dir /opt/percona-xtrabackup
# Percona 버전 표기: 마지막 점을 '-' 로 (9.7.2.3 → 9.7.2-3)
%global xb_dash    %{lua: print((rpm.expand("%{xb_ver}"):gsub("[.](%d+)$", "-%1")))}
%global tarname    percona-xtrabackup-%{xb_dash}-Linux-x86_64.glibc%{glibc}-minimal
%global source_checksum sha256sum

# --- 미리 빌드된 바이너리 처리 ---
%global debug_package     %{nil}
%global __os_install_post %{nil}
%global _binary_payload   w3.zstdio
%global _build_id_links   none
# /opt/percona-xtrabackup 아래 라이브러리를 시스템 전체에 Provides 로 노출하지 않음
%global __provides_exclude_from ^%{prefix_dir}/.*$
# 자동 의존성에서 뺄 것: lib/private 에 번들된 라이브러리 (OS 패키지 불필요)
#   번들 라이브러리가 쓰는 시스템 라이브러리(libgpg-error, libcurl ...)는 그대로 요구한다.
%global __requires_exclude ^lib(absl_[^.]*|aio|gcrypt|procps|protobuf|protobuf-lite|sasl2|icui18n|icuuc|icustubdata|icudata)\\.so.*$

Name:           percona-xtrabackup
Epoch:          2
Version:        %{xb_ver}
Release:        %{rel}%{?dist}
Summary:        Percona XtraBackup %{major} (hot backup for MySQL %{major})
License:        GPL-2.0-only
URL:            https://www.percona.com/mysql/software/percona-xtrabackup
Source0:        https://downloads.percona.com/downloads/Percona-XtraBackup-%{major}/Percona-XtraBackup-%{xb_dash}/binary/tarball/%{tarname}.tar.gz
ExclusiveArch:  x86_64
# xtrabackup --decompress 가 zstd 명령을 부른다 (--compress=zstd 백업 풀기). 라이브러리 의존성이 아니라 자동으로 안 잡힘
Requires:       zstd

%description
Percona XtraBackup %{xb_dash}, repackaged from the generic Linux tarball
(%{tarname}). Installed under %{prefix_dir}, commands in /usr/local/bin:
xtrabackup, xbstream, xbcrypt, xbcloud, xbcloud_osenv.
Backs up MySQL %{major}.x servers only (use the XtraBackup series that matches
the server major version).

%prep
%setup -q -n %{tarname}

%build
# 미리 빌드된 바이너리이므로 빌드 단계 없음

%install
install -d %{buildroot}%{prefix_dir}/lib %{buildroot}%{prefix_dir}/man/man1
cp -a bin %{buildroot}%{prefix_dir}/
cp -a lib/private %{buildroot}%{prefix_dir}/lib/
install -d %{buildroot}%{prefix_dir}/lib/plugin
cp -a lib/plugin/*.so %{buildroot}%{prefix_dir}/lib/plugin/
cp -a man/man1/xtrabackup.1 man/man1/xbstream.1 man/man1/xbcrypt.1 %{buildroot}%{prefix_dir}/man/man1/
# tarball 권한 정리: 누구나 읽기·실행 가능, 쓰기는 소유자만
chmod -R u+rwX,go+rX,go-w %{buildroot}%{prefix_dir}

# 명령어 링크: /usr/local/bin/<명령> → /opt/percona-xtrabackup/bin/<명령> (상대 경로)
install -d %{buildroot}/usr/local/bin
for b in xtrabackup xbstream xbcrypt xbcloud xbcloud_osenv; do
  [ -x %{buildroot}%{prefix_dir}/bin/$b ] || { echo "tarball 에 bin/$b 가 없습니다" >&2; exit 1; }
  ln -s ../../..%{prefix_dir}/bin/$b %{buildroot}/usr/local/bin/$b
done

%files
%{prefix_dir}
/usr/local/bin/xtrabackup
/usr/local/bin/xbstream
/usr/local/bin/xbcrypt
/usr/local/bin/xbcloud
/usr/local/bin/xbcloud_osenv
