# aws-cli-v2: AWS CLI v2 공식 설치 파일(zip) → 사내 RPM
#
#   이름     : aws-cli-v2  (aws-cli 가 아님: AL2023 의 awscli-2 가 aws-cli·awscli·python-awscli 를 Obsoletes 하므로
#                           그 이름이면 yum update 때 OS 패키지로 바뀌어 버린다)
#   Epoch    : 2      → 사내 패키지 규칙
#   Release  : N.DBA  → build-rpm.sh 가 --define "dist .DBA" 로 지정
#   저장소   : 메이저 버전별 저장소 ID (aws-cli2)
#
# 구성
#   프로그램 : /opt/aws-cli/dist/          (공식 zip 의 aws/dist 그대로: Python 과 라이브러리 내장)
#              /opt/aws-cli/bin/aws, aws_completer → ../dist/...   (공식 install 스크립트와 같은 링크)
#   명령어   : /usr/local/bin/aws, /usr/local/bin/aws_completer  (패키지가 링크를 직접 소유)
#   자동완성 : /etc/profile.d/aws-cli-completion.sh  (bash 대화형 셸에서 complete -C aws_completer aws)
#   경로에 버전이 없으므로 업데이트는 제자리 교체. 공식 install 스크립트(/usr/local/aws-cli/v2/<버전>)는 쓰지 않는다.
#
# 다른 aws 명령과의 관계
#   AL2023 기본 패키지 awscli-2(/usr/bin/aws, AMI 에 기본 설치)와 파일이 겹치지 않아 함께 설치된다.
#   PATH 에서 /usr/local/bin 이 /usr/bin 보다 앞이므로 aws 는 이 패키지를 쓴다.
#   (sudo 는 secure_path 에 /usr/local/bin 이 없으면 /usr/bin/aws 를 쓴다 → sudo /usr/local/bin/aws ...)
#
# 원본 검증
#   zip 과 같은 위치의 .sig(분리 서명)를 AWS CLI Team 공개키로 확인한다.
#   공개키: aws-cli-team.asc (AWS CLI 사용 설명서 "Installing or updating to the latest version of the AWS CLI")
#   지문  : FB5D B77F D5C1 18B8 0511 ADA8 A631 0ACC 4672 475C (만료 2027-07-01: AWS 가 만료일을 늘리면 문서의 새 키로 교체)
#
# 빌드:
#   sh build-rpm.sh packages/aws/aws-cli2/aws-cli2.spec al2023                               → 2.44.10-1.DBA
#   sh build-rpm.sh packages/aws/aws-cli2/aws-cli2.spec al2023 --define "cli_ver 2.44.9"     → 2.44.9-1.DBA
#
# Release 규칙: 새 버전은 1부터, 같은 버전에서 패키지 내용이 바뀌면 1씩 증가

%{!?cli_ver:%global cli_ver 2.44.10}
%{!?rel:%global rel 1}
%global major      2
%global prefix_dir /opt/aws-cli
%global gpg_fpr    FB5DB77FD5C118B80511ADA8A6310ACC4672475C
%global zipname    awscli-exe-linux-%{_arch}-%{cli_ver}.zip

# --- 미리 빌드된 프로그램 그대로 옮김 ---
%global debug_package       %{nil}
# strip, bytecompile, shebang 수정 등 후처리 안 함 (공식 파일 그대로)
%global __os_install_post   %{nil}
%global __arch_install_post %{nil}
%global _binary_payload     w3.zstdio
%global _build_id_links     none
# 내장 라이브러리(libpython 등)를 시스템 전체에 Provides/Requires 로 노출하지 않음
AutoReqProv:    no

Name:           aws-cli-v2
Epoch:          2
Version:        %{cli_ver}
Release:        %{rel}%{?dist}
Summary:        AWS Command Line Interface v2 (official build)
License:        Apache-2.0
URL:            https://github.com/aws/aws-cli
Source0:        https://awscli.amazonaws.com/%{zipname}
Source1:        https://awscli.amazonaws.com/%{zipname}.sig
Source2:        aws-cli-team.asc
ExclusiveArch:  x86_64 aarch64
BuildRequires:  unzip
BuildRequires:  /usr/bin/gpg
Requires:       glibc

%description
AWS CLI %{cli_ver}, repackaged from the official installer (%{zipname}).
Installed under %{prefix_dir}, commands: /usr/local/bin/aws, /usr/local/bin/aws_completer

%prep
%setup -q -c -T
# 1) 공개키 지문 확인 → 2) 분리 서명 확인 (키 파일 하나만 넣은 임시 키링)
#   (AL2023 의 gnupg2-minimal 에는 gpg-agent 가 없어 기본 키링 대신 키링 파일을 직접 지정)
export GNUPGHOME="$(mktemp -d)"
G="gpg --batch --no-default-keyring --keyring $GNUPGHOME/key.kbx"
$G -q --import %{SOURCE2} 2>/dev/null || :   # 경고로 0 이 아닐 수 있음 → 아래 지문으로 확인
[ "$($G --with-colons --fingerprint 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')" = "%{gpg_fpr}" ] \
  || { echo "공개키 지문이 다릅니다: %{SOURCE2}" >&2; exit 1; }
$G --status-fd 1 --verify %{SOURCE1} %{SOURCE0} 2>/dev/null | grep -q "^\[GNUPG:\] VALIDSIG %{gpg_fpr} " \
  || { echo "서명 확인 실패: %{SOURCE0} (공개키가 만료됐다면 AWS 문서의 새 키로 aws-cli-team.asc 교체)" >&2; exit 1; }
rm -rf "$GNUPGHOME"; unset GNUPGHOME G
echo "서명 확인: %{zipname} (AWS CLI Team %{gpg_fpr})"
unzip -q %{SOURCE0}

%build
# 미리 빌드된 프로그램: 버전만 확인
[ "$(aws/dist/aws --version 2>&1 | awk '{print $1}')" = "aws-cli/%{cli_ver}" ] \
  || { echo "zip 안의 aws 버전이 %{cli_ver} 가 아닙니다: $(aws/dist/aws --version 2>&1)" >&2; exit 1; }

%install
install -d %{buildroot}%{prefix_dir}/bin
cp -a aws/dist %{buildroot}%{prefix_dir}/
install -m 0644 aws/README.md aws/THIRD_PARTY_LICENSES %{buildroot}%{prefix_dir}/
# 공식 install 스크립트와 같은 bin 링크
ln -s ../dist/aws           %{buildroot}%{prefix_dir}/bin/aws
ln -s ../dist/aws_completer %{buildroot}%{prefix_dir}/bin/aws_completer

# 명령어 링크 (상대 경로)
install -d %{buildroot}/usr/local/bin
ln -s ../../..%{prefix_dir}/bin/aws           %{buildroot}/usr/local/bin/aws
ln -s ../../..%{prefix_dir}/bin/aws_completer %{buildroot}/usr/local/bin/aws_completer

# bash 자동완성 (대화형 bash 에서만)
install -d %{buildroot}%{_sysconfdir}/profile.d
cat > %{buildroot}%{_sysconfdir}/profile.d/aws-cli-completion.sh <<'EOF'
# aws-cli 패키지: aws 명령 자동완성 (bash 대화형 셸)
if [ -n "${BASH_VERSION:-}" ]; then
  case $- in *i*) complete -C /usr/local/bin/aws_completer aws ;; esac
fi
EOF

%files
%{prefix_dir}
/usr/local/bin/aws
/usr/local/bin/aws_completer
%{_sysconfdir}/profile.d/aws-cli-completion.sh
