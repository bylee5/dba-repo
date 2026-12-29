# pt-binlog-backfill: MySQL binlog 의 행 변경 중 고른 테이블·종류만 다른 서버에 다시 적용 (Go 단일 실행 파일) → 사내 RPM
#
#   이름     : pt-binlog-backfill
#   Epoch    : 2      → 사내 패키지 규칙
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : pt-binlog-backfill0 (메이저 0)
#   원본     : https://github.com/Percona-Lab/pt-binlog-backfill 릴리스의
#              pt-binlog-backfill-<버전>-linux-<CPU>.tar.gz, 릴리스의 SHA256SUMS 로 검증
#   라이선스 : 저장소에 라이선스 표기가 없음 (2026-12-29 확인). 사내 저장소(VPC 전용)에만 배포하기로 함
#
# 구성
#   실행 파일 : /opt/pt-binlog-backfill/bin/pt-binlog-backfill  (정적 링크, 필요한 패키지 없음)
#   명령어   : /usr/local/bin/pt-binlog-backfill  (패키지가 링크를 직접 소유)
#   설정     : 없음 (사용자별 ~/.pt-binlog-backfill.conf 또는 --config)
#   binlog 를 읽을 때 mysqlbinlog(8.0 이상)가 PATH 에 있어야 함 → DB 서버의 사내 mysql 패키지
#   (/usr/local/bin/mysqlbinlog). mysql 패키지 전체를 의존성으로 걸지는 않는다.
#   데이터를 바꾸는 것은 "apply --execute" 뿐 (대상 서버만). 나머지 명령은 파일을 읽거나 읽기 전용 조회
#
# 빌드:
#   sh build-rpm.sh packages/percona/pt-binlog-backfill0/pt-binlog-backfill0.spec al2023
#   sh build-rpm.sh packages/percona/pt-binlog-backfill0/pt-binlog-backfill0.spec al2023 --define "ptbb_ver 0.4.0"
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?ptbb_ver:%global ptbb_ver 0.4.0}
%{!?rel:%global rel 1}
%global major      0
%global prefix_dir /opt/pt-binlog-backfill
%global tarname    pt-binlog-backfill-%{ptbb_ver}-linux-%{goarch}

%ifarch x86_64
%global goarch amd64
%endif
%ifarch aarch64
%global goarch arm64
%endif

%global debug_package     %{nil}
%global _build_id_links   none
# 벤더가 만든 실행 파일을 그대로 담는다 (strip 등 후처리 생략)
%global __os_install_post %{nil}
%global __provides_exclude_from ^%{prefix_dir}/.*$

Name:           pt-binlog-backfill
Epoch:          2
Version:        %{ptbb_ver}
Release:        %{rel}%{?dist}
Summary:        Replay chosen row changes from MySQL binlogs onto another server
# 원본 저장소에 라이선스 표기 없음 (위 설명 참고)
License:        LicenseRef-not-stated
URL:            https://github.com/Percona-Lab/pt-binlog-backfill
Source0:        https://github.com/Percona-Lab/pt-binlog-backfill/releases/download/v%{ptbb_ver}/%{tarname}.tar.gz
Source1:        https://github.com/Percona-Lab/pt-binlog-backfill/releases/download/v%{ptbb_ver}/SHA256SUMS#/pt-binlog-backfill-%{ptbb_ver}-SHA256SUMS
ExclusiveArch:  x86_64 aarch64

%description
pt-binlog-backfill %{ptbb_ver}: replays chosen row changes (by table and change type) from
MySQL binary logs onto another server, with ranges by binlog coordinates, GTIDs or UTC times.
Single static binary (Go). Reading binlogs needs mysqlbinlog (8.0 or newer) in PATH.
Installed under %{prefix_dir}, command: /usr/local/bin/pt-binlog-backfill

%prep
# 원본 무결성 확인 (릴리스의 SHA256SUMS)
(cd %{_sourcedir} && grep ' %{tarname}\.tar\.gz$' pt-binlog-backfill-%{ptbb_ver}-SHA256SUMS | sha256sum -c -)
%setup -q -n %{tarname}

%build
# 미리 빌드된 실행 파일. 버전이 맞는지만 확인 (빌드 아키텍처와 같을 때)
if [ "$(uname -m)" = %{_target_cpu} ]; then
  ./pt-binlog-backfill --version | grep -q '^pt-binlog-backfill %{ptbb_ver} ' \
    || { echo "pt-binlog-backfill --version 이 %{ptbb_ver} 이 아닙니다: $(./pt-binlog-backfill --version)"; exit 1; }
fi

%install
install -D -m 0755 pt-binlog-backfill %{buildroot}%{prefix_dir}/bin/pt-binlog-backfill
install -m 0644 README.rst %{buildroot}%{prefix_dir}/
# 명령어 링크: /usr/local/bin/pt-binlog-backfill → /opt/pt-binlog-backfill/bin/pt-binlog-backfill (상대 경로)
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/pt-binlog-backfill %{buildroot}/usr/local/bin/pt-binlog-backfill

%files
%dir %{prefix_dir}
%{prefix_dir}/bin
%doc %{prefix_dir}/README.rst
/usr/local/bin/pt-binlog-backfill
