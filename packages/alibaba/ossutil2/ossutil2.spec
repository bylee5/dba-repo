# ossutil: Alibaba Cloud OSS 명령줄 도구 2.x 공식 zip → 사내 RPM
#
#   이름     : ossutil
#   Epoch    : 2      → 사내 패키지 규칙
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (ossutil2)
#
# 구성
#   실행 파일 : /opt/ossutil/bin/ossutil    (Go 단일 실행 파일, 경로에 버전 없음 → 제자리 교체)
#   명령어    : /usr/local/bin/ossutil      (패키지가 링크를 직접 소유)
#   설정      : ~/.ossutilconfig            (사용자별, 패키지에 포함하지 않음)
#   ossutil update(자체 업데이트)는 쓰지 않는다: 업데이트는 yum 으로.
#
# 원본: https://gosspublic.alicdn.com/ossutil/v2/<버전>/ossutil-<버전>-linux-<arch>.zip
#   (GitHub aliyun/ossutil 은 1.x 만 있음. 2.x 는 소스 저장소·라이선스 표기 없음 → 사내 저장소에만 배포)
#
# 원본 검증: 공식 설치 문서("Install ossutil 2.0")의 SHA256 표.
#   다운로드 위치에 체크섬 파일이 없고 문서에는 최신 버전 값만 실리므로,
#   새 버전마다 문서의 값을 ossutil-SHA256SUMS 에 한 줄씩 추가한다 (없는 버전은 빌드 중단).
#   자동 배포(test-env.sh 의 list_versions)도 이 파일에 있는 버전만 대상으로 한다.
#
# 빌드:
#   sh build-rpm.sh packages/alibaba/ossutil2/ossutil2.spec alinux4                            → 2.4.1-1.DBA
#   sh build-rpm.sh packages/alibaba/ossutil2/ossutil2.spec alinux4 --define "oss_ver 2.4.1"
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?oss_ver:%global oss_ver 2.4.1}
%{!?rel:%global rel 1}
%global major      2
%global prefix_dir /opt/ossutil

%ifarch x86_64
%global goarch     amd64
%endif
%ifarch aarch64
%global goarch     arm64
%endif
%global zipname    ossutil-%{oss_ver}-linux-%{goarch}

# --- 미리 빌드된 실행 파일 ---
%global debug_package     %{nil}
%global __os_install_post %{nil}
%global _binary_payload   w3.zstdio
%global _build_id_links   none

Name:           ossutil
Epoch:          2
Version:        %{oss_ver}
Release:        %{rel}%{?dist}
Summary:        Alibaba Cloud OSS command line tool (ossutil 2)
License:        LicenseRef-not-stated
URL:            https://www.alibabacloud.com/help/en/oss/developer-reference/install-ossutil2
Source0:        https://gosspublic.alicdn.com/ossutil/v2/%{oss_ver}/%{zipname}.zip
Source1:        ossutil-SHA256SUMS
ExclusiveArch:  x86_64 aarch64
BuildRequires:  unzip

%description
ossutil %{oss_ver} (Alibaba Cloud OSS command line tool), repackaged from the official zip (%{zipname}.zip).
Installed under %{prefix_dir}, command: /usr/local/bin/ossutil

%prep
%setup -q -c -T
# 공식 문서의 SHA256 (ossutil-SHA256SUMS 에 기록한 값)과 비교
grep -qE "  %{zipname}\.zip$" %{SOURCE1} \
  || { echo "ossutil-SHA256SUMS 에 %{zipname}.zip 이 없습니다. 공식 설치 문서의 SHA256 을 확인해 추가하세요." >&2; exit 1; }
(cd %{_sourcedir} && grep -E "  %{zipname}\.zip$" %{SOURCE1} | sha256sum -c -) \
  || { echo "SHA256 이 공식 문서 값과 다릅니다: %{zipname}.zip" >&2; exit 1; }
unzip -q %{SOURCE0}

%build
# 미리 빌드된 실행 파일: 버전만 확인
%{zipname}/ossutil version 2>&1 | grep -qw "%{oss_ver}" \
  || { echo "zip 안의 ossutil 버전이 %{oss_ver} 가 아닙니다: $(%{zipname}/ossutil version 2>&1 | head -2)" >&2; exit 1; }

%install
install -D -m 0755 %{zipname}/ossutil %{buildroot}%{prefix_dir}/bin/ossutil
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/ossutil %{buildroot}/usr/local/bin/ossutil

%files
%{prefix_dir}
/usr/local/bin/ossutil
