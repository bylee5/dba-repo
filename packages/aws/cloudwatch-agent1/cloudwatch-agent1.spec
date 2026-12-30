# amazon-cloudwatch-agent: Amazon CloudWatch Agent 공식 RPM → 사내 RPM (재패키징)
#
#   이름     : amazon-cloudwatch-agent  (공식 패키지와 같은 이름. AL2023 기본 저장소의 같은 이름 패키지보다 Epoch 2 로 우선)
#   Epoch    : 2      → 사내 패키지 규칙. 공식 패키지(Epoch 없음)보다 항상 우선
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : cloudwatch-agent1 (버전 1.x)
#
# 재패키징 방식 (datadog-agent 와 같음)
#   공식 RPM(amazoncloudwatch-agent.s3.amazonaws.com)의 파일·권한·설치 스크립트를 그대로 옮기고
#   이름/버전 규칙(Epoch, Release)만 사내 규칙으로 바꾼다.
#   - 설치 스크립트(%pre: cwagent 계정 생성·업그레이드 전 정지, %preun: 삭제 시 정지,
#     %posttrans: 실행 중이면 재시작)는 공식 RPM 에서 추출해 그대로 사용
#   - 설정 파일 표시(common-config.toml = %config(noreplace))도 공식 RPM 과 같게
#   - 공식 RPM 의 /usr/lib/.build-id 링크는 넣지 않음 (다른 패키지와 충돌 방지)
#
# 원본 검증
#   공식 RPM 자체에는 서명이 없고, 같은 위치의 .sig(분리 서명)를 Amazon CloudWatch Agent 공개키로 확인한다.
#   공개키: amazon-cloudwatch-agent.gpg (https://amazoncloudwatch-agent.s3.amazonaws.com/assets/amazon-cloudwatch-agent.gpg)
#   지문  : 9376 16F3 450B 7D80 6CBD 9725 D581 6730 3B78 9C72 (AWS 문서 "Verify the signature of the CloudWatch agent package")
#
# 버전
#   공식 버전은 1.300075.0b2061 처럼 빌드 번호(b…)까지 포함하고, 다운로드 경로도 이 값을 쓴다.
#   사내 RPM 버전은 숫자만 쓰는 규칙(자동 배포 스크립트가 숫자와 점만 읽음)에 맞춰 b 를 점으로 바꾼다:
#     공식 1.300075.0b2061 ↔ RPM 1.300075.0.2061   (xtrabackup 의 X.Y.Z-N → X.Y.Z.N 과 같은 방식)
#   과거 버전의 빌드 번호는 공개 목록이 없어 최신 버전(info/latest/CWAGENT_VERSION)만 따라간다.
#   x86_64/aarch64 공식 RPM 은 OS 구분(amazon_linux, redhat, centos) 없이 같은 파일이다.
#
# 설정 (패키지에 포함하지 않음)
#   에이전트 설정 JSON 은 서버에서 작성한 뒤 적용한다:
#     /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s -c file:/경로/config.json
#   적용 결과는 /opt/aws/amazon-cloudwatch-agent/etc/ 아래에 생기며 패키지 파일이 아니므로 업데이트/삭제 시에도 남는다.
#
# 빌드:
#   sh build-rpm.sh packages/aws/cloudwatch-agent1/cloudwatch-agent1.spec al2023                                   → 1.300075.0.2061-1.DBA
#   sh build-rpm.sh packages/aws/cloudwatch-agent1/cloudwatch-agent1.spec al2023 --define "cw_ver 1.300075.0.2061"
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?cw_ver:%global cw_ver 1.300075.0.2061}
%{!?rel:%global rel 1}
# 공식 버전: 마지막 .N → bN (1.300075.0.2061 → 1.300075.0b2061)
%global vendor_ver %{lua: local v = rpm.expand("%{cw_ver}"); print((v:gsub("%.(%d+)$", "b%1")))}
%global major      1
%global gpg_fpr    937616F3450B7D806CBD9725D58167303B789C72

%ifarch x86_64
%global cw_arch    amd64
%endif
%ifarch aarch64
%global cw_arch    arm64
%endif
%global cw_url     https://amazoncloudwatch-agent.s3.amazonaws.com/redhat/%{cw_arch}/%{vendor_ver}/amazon-cloudwatch-agent.rpm
# 공식 파일 이름은 버전마다 같으므로 원본 보관소에는 버전·아키텍처를 붙여 보관
%global vendor_rpm amazon-cloudwatch-agent-%{vendor_ver}.%{_arch}.rpm

# --- 미리 빌드된 패키지 그대로 옮김 ---
%global debug_package       %{nil}
%global __os_install_post   %{nil}
%global __arch_install_post %{nil}
%global _binary_payload     w3.zstdio
%global _build_id_links     none
# 공식 RPM 과 같이 자동 의존성/Provides 생성 안 함
AutoReqProv:    no

Name:           amazon-cloudwatch-agent
Epoch:          2
Version:        %{cw_ver}
Release:        %{rel}%{?dist}
Summary:        Amazon CloudWatch Agent (repackaged from the official RPM)
License:        MIT
URL:            https://github.com/aws/amazon-cloudwatch-agent
Source0:        %{cw_url}#/%{vendor_rpm}
Source1:        %{cw_url}.sig#/%{vendor_rpm}.sig
Source2:        amazon-cloudwatch-agent.gpg
ExclusiveArch:  x86_64 aarch64
BuildRequires:  cpio
BuildRequires:  /usr/bin/gpg

# 공식 RPM 은 /bin/sh 만 요구하지만, %pre 의 계정 생성(groupadd/useradd)에 필요한 것을 밝혀 둠
Requires(pre):  shadow-utils
Requires:       /bin/sh

%description
Amazon CloudWatch Agent %{vendor_ver}, repackaged from the official RPM
with the company versioning rules. Files and install scripts are unchanged.
The agent configuration (JSON) is not included.

%prep
%setup -q -c -T
# 1) 공개키 지문 확인 → 2) 분리 서명 확인 (키 파일 하나만 넣은 임시 키링)
#   (AL2023 의 gnupg2-minimal 에는 gpg-agent 가 없어 기본 키링 대신 키링 파일을 직접 지정)
export GNUPGHOME="$(mktemp -d)"
G="gpg --batch --no-default-keyring --keyring $GNUPGHOME/key.kbx"
$G -q --import %{SOURCE2} 2>/dev/null || :   # 키 선호 알고리즘 경고로 0 이 아닐 수 있음 → 아래 지문으로 확인
[ "$($G --with-colons --fingerprint 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')" = "%{gpg_fpr}" ] \
  || { echo "공개키 지문이 다릅니다: %{SOURCE2}" >&2; exit 1; }
$G --status-fd 1 --verify %{SOURCE1} %{SOURCE0} 2>/dev/null | grep -q "^\[GNUPG:\] VALIDSIG %{gpg_fpr} " \
  || { echo "서명 확인 실패: %{SOURCE0}" >&2; exit 1; }
rm -rf "$GNUPGHOME"; unset GNUPGHOME G
echo "서명 확인: %{vendor_rpm} (Amazon CloudWatch Agent %{gpg_fpr})"

# 원본 RPM 의 이름/버전 확인
[ "$(rpm -qp --qf '%%{NAME} %%{VERSION} %%{ARCH}' %{SOURCE0} 2>/dev/null)" = "amazon-cloudwatch-agent %{vendor_ver} %{_arch}" ] \
  || { echo "원본 RPM 이 amazon-cloudwatch-agent %{vendor_ver} %{_arch} 가 아닙니다: %{SOURCE0}" >&2; exit 1; }

# 설치 스크립트 추출 (아래 %%pre -f 등으로 그대로 사용)
for t in PREIN POSTIN PREUN POSTUN PRETRANS POSTTRANS; do
  rpm -qp --qf "%%{$t}" %{SOURCE0} 2>/dev/null > script-$t.sh
  [ "$(cat script-$t.sh)" = "(none)" ] && : > script-$t.sh
done
# 공식 RPM 에 없는 단계가 생기면(벤더 변경) 이 spec 도 함께 고쳐야 하므로 빌드 중단
for t in POSTIN POSTUN PRETRANS; do
  [ ! -s script-$t.sh ] || { echo "공식 RPM 에 $t 스크립트가 새로 생겼습니다. spec 을 확인하세요." >&2; exit 1; }
done
# 트리거도 같은 이유로 확인
[ -z "$(rpm -qp --triggers %{SOURCE0} 2>/dev/null)" ] \
  || { echo "공식 RPM 에 트리거가 생겼습니다. spec 을 확인하세요." >&2; exit 1; }

# 파일 목록 + 권한 + 설정 파일 표시 → %%files 목록 (/usr/lib/.build-id 는 제외)
rpm -qp --qf '[%%{FILEFLAGS} %%{FILEMODES} %%{FILENAMES}\n]' %{SOURCE0} 2>/dev/null | while read -r flags mode path; do
  case "$path" in /usr/lib/.build-id|/usr/lib/.build-id/*) continue ;; esac
  type=$(( mode & 0170000 ))
  perm=$(printf '%%04o' $(( mode & 07777 )))
  cfg=""
  if [ $(( flags & 1 )) -ne 0 ]; then
    if [ $(( flags & 16 )) -ne 0 ]; then cfg='%%config(noreplace) '; else cfg='%%config '; fi
  fi
  if [ "$type" -eq $(( 0040000 )) ]; then
    printf '%%%%dir %%%%attr(%%s,root,root) "%%s"\n' "$perm" "$path"
  elif [ "$type" -eq $(( 0120000 )) ]; then
    printf '"%%s"\n' "$path"
  else
    printf '%%s%%%%attr(%%s,root,root) "%%s"\n' "$cfg" "$perm" "$path"
  fi
done > files.list
echo "파일 목록: $(wc -l < files.list) 개"; cat files.list
# 공식 RPM 은 모든 파일이 root 소유: 다르면 위 목록 생성 방식을 고쳐야 함
[ -z "$(rpm -qp --qf '[%%{FILEUSERNAME}:%%{FILEGROUPNAME}\n]' %{SOURCE0} 2>/dev/null | grep -v '^root:root$')" ] \
  || { echo "공식 RPM 에 root 가 아닌 소유자가 있습니다. spec 을 확인하세요." >&2; exit 1; }

%build
# 미리 빌드된 패키지이므로 빌드 단계 없음

%install
mkdir -p %{buildroot}
cd %{buildroot}
rpm2cpio %{SOURCE0} | cpio -idm --quiet
rm -rf %{buildroot}/usr/lib/.build-id
# 빈 상위 폴더가 남으면 지움 (다른 파일이 없을 때만)
rmdir %{buildroot}/usr/lib 2>/dev/null || :

%pre -f script-PREIN.sh
%preun -f script-PREUN.sh
%posttrans -f script-POSTTRANS.sh

%files -f files.list
