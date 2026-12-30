# aliyun-cli: Alibaba Cloud CLI 3.x 릴리스 tarball → 사내 RPM
#
#   이름     : aliyun-cli
#   Epoch    : 2      → 사내 패키지 규칙
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (aliyun-cli3)
#
# 구성
#   실행 파일 : /opt/aliyun-cli/bin/aliyun   (Go 단일 실행 파일, 경로에 버전 없음 → 제자리 교체)
#   명령어    : /usr/local/bin/aliyun        (패키지가 링크를 직접 소유)
#   설정      : ~/.aliyun/config.json        (사용자별, 패키지에 포함하지 않음)
#   aliyun 은 기본으로 새 버전 확인을 하지 않는다. 자동완성(aliyun auto-completion)은 ~/.bashrc 를 고치므로 패키지에서 하지 않음.
#
# 원본 검증: 같은 릴리스의 SHASUMS256.txt (%prep 에서 sha256sum -c)
#   (릴리스에 minisign 서명도 있으나 공개키 안내가 없어 쓰지 않음)
#
# 빌드:
#   sh build-rpm.sh packages/alibaba/aliyun-cli3/aliyun-cli3.spec alinux4                           → 3.7.6-1.DBA
#   sh build-rpm.sh packages/alibaba/aliyun-cli3/aliyun-cli3.spec alinux4 --define "acli_ver 3.7.5" → 3.7.5-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?acli_ver:%global acli_ver 3.7.6}
%{!?rel:%global rel 1}
%global major      3
%global prefix_dir /opt/aliyun-cli

%ifarch x86_64
%global goarch     amd64
%endif
%ifarch aarch64
%global goarch     arm64
%endif
%global tarname    aliyun-cli-linux-%{acli_ver}-%{goarch}
%global rel_url    https://github.com/aliyun/aliyun-cli/releases/download/v%{acli_ver}

# --- 미리 빌드된 실행 파일 ---
%global debug_package     %{nil}
%global __os_install_post %{nil}
%global _binary_payload   w3.zstdio
%global _build_id_links   none

Name:           aliyun-cli
Epoch:          2
Version:        %{acli_ver}
Release:        %{rel}%{?dist}
Summary:        Alibaba Cloud Command Line Interface (aliyun)
License:        Apache-2.0
URL:            https://github.com/aliyun/aliyun-cli
Source0:        %{rel_url}/%{tarname}.tgz
Source1:        %{rel_url}/SHASUMS256.txt#/aliyun-cli-%{acli_ver}-SHASUMS256.txt
ExclusiveArch:  x86_64 aarch64

%description
Alibaba Cloud CLI %{acli_ver} (aliyun), repackaged from the release tarball (%{tarname}.tgz).
Installed under %{prefix_dir}, command: /usr/local/bin/aliyun

%prep
%setup -q -c -T
# 릴리스 SHASUMS256.txt 로 확인 (형식: "<sha256> *<파일>")
(cd %{_sourcedir} && grep -E "[ *]%{tarname}\.tgz$" aliyun-cli-%{acli_ver}-SHASUMS256.txt | sha256sum -c -) \
  || { echo "SHA256 이 릴리스 SHASUMS256.txt 와 다릅니다: %{tarname}.tgz" >&2; exit 1; }
tar xzf %{SOURCE0}

%build
# 미리 빌드된 실행 파일: 버전만 확인
[ "$(./aliyun version 2>/dev/null | head -1)" = "%{acli_ver}" ] \
  || { echo "tarball 안의 aliyun 버전이 %{acli_ver} 가 아닙니다: $(./aliyun version 2>&1 | head -1)" >&2; exit 1; }

%install
install -D -m 0755 aliyun %{buildroot}%{prefix_dir}/bin/aliyun
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/aliyun %{buildroot}/usr/local/bin/aliyun

%files
%{prefix_dir}
/usr/local/bin/aliyun
