<#
.SYNOPSIS
  사내 저장소(S3)에서 AWS CLI v2 또는 Amazon CloudWatch Agent MSI 를 받아 설치/업그레이드한다.
  (Windows 서버에서 관리자 권한으로 실행)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 MSI 를 받는다 (버전 미지정 시 <RepoUrl>/LATEST)
  2) SHA256 과 Amazon Web Services 코드 서명(Authenticode)을 확인한다. 하나라도 다르면 설치하지 않는다.
  3) msiexec 로 조용히 설치한다. 이미 설치되어 있으면 같은 명령으로 업그레이드된다.
  4) 설치 뒤 버전을 확인한다.
       aws-cli2          : C:\Program Files\Amazon\AWSCLIV2\aws.exe --version   (PATH 는 MSI 가 추가, 새 콘솔부터)
       cloudwatch-agent1 : amazon-cloudwatch-agent-ctl.ps1 -a status 의 version
  CloudWatch Agent 는 설정이 없으면 시작하지 않는다. -ConfigFile 을 주면 설정을 검증·적용하고 시작한다
  (EC2 인스턴스 역할에 CloudWatchAgentServerPolicy 필요). 이미 실행 중이면 업그레이드 뒤 MSI 가 다시 시작한다.

.EXAMPLE
  .\install-aws-msi.ps1 -Repo aws-cli2 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/aws-cli2
  .\install-aws-msi.ps1 -Repo cloudwatch-agent1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/cloudwatch-agent1 -ConfigFile C:\ProgramData\DBA\cwagent\config.json
  .\install-aws-msi.ps1 -Repo aws-cli2 -RepoUrl D:\repo\windows\aws-cli2 -DownloadOnly     # 받기·검증만
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('aws-cli2', 'cloudwatch-agent1')][string]$Repo,
  [Parameter(Mandatory = $true)][string]$RepoUrl,       # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$ConfigFile,                                   # cloudwatch-agent1: 에이전트 설정 JSON (주면 적용 후 시작)
  [ValidateSet('ec2', 'onPremise')][string]$Mode = 'ec2',
  [string]$LogDir = $env:TEMP,
  [switch]$DownloadOnly
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'
$SignerRe = '(^|, )O="?Amazon Web Services, Inc\.?"?(,|$)'
$Cfg = @{
  'aws-cli2'          = @{ Prefix = 'aws-cli-v2-';              Product = 'AWS Command Line Interface v2' }
  'cloudwatch-agent1' = @{ Prefix = 'amazon-cloudwatch-agent-'; Product = 'Amazon CloudWatch Agent' }
}[$Repo]
$AwsExe = 'C:\Program Files\Amazon\AWSCLIV2\aws.exe'
$CwCtl  = 'C:\Program Files\Amazon\AmazonCloudWatchAgent\amazon-cloudwatch-agent-ctl.ps1'
$RepoUrl = $RepoUrl.TrimEnd('/', '\')
$IsLocal = Test-Path -LiteralPath $RepoUrl -PathType Container

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "    [OK] $m" -ForegroundColor Green }
function Get-RepoText($name) {
  if ($IsLocal) { return [IO.File]::ReadAllText((Join-Path $RepoUrl $name)) }
  $c = (Invoke-WebRequest "$RepoUrl/$name" -UseBasicParsing).Content
  if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
  return $c
}
function Save-RepoFile($name, $dest) {
  if ($IsLocal) { Copy-Item -LiteralPath (Join-Path $RepoUrl $name) $dest } else { Invoke-WebRequest "$RepoUrl/$name" -OutFile $dest -UseBasicParsing }
}
# 설치된 버전 (사내 표기: aws-cli 2.44.10, CloudWatch 1.300075.0.2061). 없으면 ''
function Get-InstalledVersion {
  if ($Repo -eq 'aws-cli2') {
    if (-not (Test-Path $AwsExe)) { return '' }
    $o = (& $AwsExe --version 2>&1 | Out-String)
    if ($o -match 'aws-cli/(\d+\.\d+\.\d+)') { return $Matches[1] } else { return '' }
  }
  if (-not (Test-Path $CwCtl)) { return '' }
  $o = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $CwCtl -a status 2>&1 | Out-String)
  if ($o -match '"version"\s*:\s*"(\d+\.\d+\.\d+)b(\d+)"') { return "$($Matches[1]).$($Matches[2])" } else { return '' }
}

if (-not $DownloadOnly) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw '관리자 권한으로 실행하세요.' }
}
if ($ConfigFile -and $Repo -ne 'cloudwatch-agent1') { throw '-ConfigFile 은 cloudwatch-agent1 에만 씁니다.' }
if ($ConfigFile -and -not (Test-Path -LiteralPath $ConfigFile)) { throw "설정 파일이 없습니다: $ConfigFile" }

# ---------- 설치할 버전 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$name = "$($Cfg.Prefix)$Version-x86_64.msi"
$installed = if ($DownloadOnly) { '' } else { Get-InstalledVersion }
Write-Step "$($Cfg.Product): 설치 대상 $Version (현재: $(if ($installed) { $installed } else { '없음' }))"

$work = Join-Path $env:TEMP "aws-msi-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
try {
  # ---------- 다운로드 + 검증 ----------
  Write-Step "다운로드: $RepoUrl/$name"
  $sums = Get-RepoText 'SHA256SUMS'
  $expect = ($sums -split "`n" | Where-Object { $_ -match "\s$([regex]::Escape($name))\s*$" } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
  if (-not $expect) { throw "SHA256SUMS 에 $name 이 없습니다." }
  $msi = Join-Path $work $name
  Save-RepoFile $name $msi
  $hash = (Get-FileHash $msi -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect.ToLower()) { throw "SHA256 이 다릅니다. 기대 $expect, 실제 $hash" }
  Write-Ok 'SHA256 일치'
  $sig = Get-AuthenticodeSignature -FilePath $msi
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch $SignerRe) {
    throw "Amazon Web Services 코드 서명이 확인되지 않습니다: $($sig.Status) $($sig.SignerCertificate.Subject)"
  }
  Write-Ok 'Amazon Web Services 코드 서명 유효'
  if ($DownloadOnly) { Write-Step '받기·검증 완료 (-DownloadOnly: 설치하지 않음)'; return }

  # ---------- 설치 / 업그레이드 ----------
  if ($installed -eq $Version) {
    Write-Ok '이미 같은 버전이 설치되어 있습니다.'
  } else {
    $log = Join-Path $LogDir "$($Cfg.Prefix)$Version-install.log"
    Write-Step "msiexec 실행 (로그: $log)"
    $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', '/l*v', "`"$log`"") -Wait -PassThru
    if ($p.ExitCode -notin 0, 3010) { throw "설치 실패 (msiexec 종료 코드 $($p.ExitCode)). 로그 확인: $log" }
    $now = Get-InstalledVersion
    if ($now -ne $Version) { throw "설치 후 버전이 다릅니다: '$now' (기대: $Version)" }
    Write-Ok "설치 완료: $($Cfg.Product) $now$(if ($p.ExitCode -eq 3010) { ' (재부팅 필요)' })"
  }

  # ---------- CloudWatch: 설정 적용 ----------
  if ($Repo -eq 'cloudwatch-agent1') {
    if ($ConfigFile) {
      Write-Step "설정 검증·적용 후 시작: $ConfigFile (모드 $Mode)"
      & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $CwCtl -a fetch-config -m $Mode -s -c "file:$((Resolve-Path -LiteralPath $ConfigFile).Path)"
      if ($LASTEXITCODE -ne 0) { throw "설정 적용 실패 (amazon-cloudwatch-agent-ctl.ps1 종료 코드 $LASTEXITCODE)" }
    }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $CwCtl -a status
    if (-not $ConfigFile) {
      Write-Host '    설정 적용: amazon-cloudwatch-agent-ctl.ps1 -a fetch-config -m ec2 -s -c file:<config.json>  (또는 이 스크립트에 -ConfigFile)'
    }
  } else {
    Write-Host '    새로 연 콘솔에서 aws 명령을 쓸 수 있습니다 (PATH 는 MSI 가 추가).'
  }
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
