<#
.SYNOPSIS
  사내 저장소(S3/OSS)에서 Alibaba Cloud CLI(aliyun) 또는 ossutil 2 Windows zip 을 받아 설치/업그레이드한다.
  (Windows 서버에서 관리자 권한으로 실행)

.DESCRIPTION
  1) <RepoUrl>/SHA256SUMS 와 zip 을 받는다 (버전 미지정 시 <RepoUrl>/LATEST). SHA256 이 다르면 설치하지 않는다.
  2) zip 안의 exe 버전이 맞는지 확인한다 (두 실행 파일 모두 코드 서명 없음).
  3) <Prefix>\<도구>\ 에 exe 를 넣는다 (같은 자리에 교체, 이전 exe 는 .old 로 한 벌 남김).
       aliyun-cli3 : C:\Program Files\DBA\aliyun-cli\aliyun.exe
       ossutil2    : C:\Program Files\DBA\ossutil\ossutil.exe
  4) 그 폴더를 시스템 PATH 에 넣는다 (새로 연 콘솔부터 적용).
  설정(aliyun: %USERPROFILE%\.aliyun\config.json, ossutil: %USERPROFILE%\.ossutilconfig)은 건드리지 않는다.
  ossutil update(자체 업데이트)는 쓰지 않는다: 업데이트는 이 스크립트로.

.EXAMPLE
  .\install-alibaba-cli.ps1 -Repo aliyun-cli3 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/aliyun-cli3
  .\install-alibaba-cli.ps1 -Repo ossutil2    -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/ossutil2 -Version 2.4.1
  .\install-alibaba-cli.ps1 -Repo ossutil2    -RepoUrl D:\repo\windows\ossutil2 -DownloadOnly     # 받기·검증만
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('aliyun-cli3', 'ossutil2')][string]$Repo,
  [Parameter(Mandatory = $true)][string]$RepoUrl,       # https 주소 또는 로컬/공유 폴더
  [string]$Version,
  [string]$Prefix = 'C:\Program Files\DBA',
  [switch]$DownloadOnly
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'
$Cfg = @{
  'aliyun-cli3' = @{ Prefix = 'aliyun-cli-'; Dir = 'aliyun-cli'; Exe = 'aliyun.exe';  Name = 'Alibaba Cloud CLI' }
  'ossutil2'    = @{ Prefix = 'ossutil-';    Dir = 'ossutil';    Exe = 'ossutil.exe'; Name = 'ossutil' }
}[$Repo]
$AppDir = Join-Path $Prefix $Cfg.Dir
$Target = Join-Path $AppDir $Cfg.Exe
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
function Get-ExeVersion($exe) { if (Test-Path $exe) { (& $exe version 2>&1 | Select-Object -First 1 | Out-String).Trim() } else { '' } }

if (-not $DownloadOnly) {
  $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $admin) { throw '관리자 권한으로 실행하세요.' }
}

# ---------- 설치할 버전 ----------
if (-not $Version) { $Version = (Get-RepoText 'LATEST').Trim() }
$name = "$($Cfg.Prefix)$Version-x86_64.zip"
$installed = Get-ExeVersion $Target
Write-Step "$($Cfg.Name): 설치 대상 $Version (현재: $(if ($installed) { $installed } else { '없음' }))"

$work = Join-Path $env:TEMP "alibaba-cli-$PID"
New-Item -ItemType Directory -Force $work | Out-Null
try {
  # ---------- 다운로드 + 검증 ----------
  Write-Step "다운로드: $RepoUrl/$name"
  $sums = Get-RepoText 'SHA256SUMS'
  $expect = ($sums -split "`n" | Where-Object { $_ -match "\s$([regex]::Escape($name))\s*$" } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
  if (-not $expect) { throw "SHA256SUMS 에 $name 이 없습니다." }
  $zip = Join-Path $work $name
  Save-RepoFile $name $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect.ToLower()) { throw "SHA256 이 다릅니다. 기대 $expect, 실제 $hash" }
  Write-Ok 'SHA256 일치'
  Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $work 'x')
  $src = Get-ChildItem (Join-Path $work 'x') -Recurse -Filter $Cfg.Exe | Select-Object -First 1
  if (-not $src) { throw "zip 에 $($Cfg.Exe) 가 없습니다." }
  $v = Get-ExeVersion $src.FullName
  if ($v -ne $Version) { throw "$($Cfg.Exe) 버전이 다릅니다: $v (기대: $Version)" }
  Write-Ok "$($Cfg.Exe) 버전 $Version"
  if ($DownloadOnly) { Write-Step '받기·검증 완료 (-DownloadOnly: 설치하지 않음)'; return }

  # ---------- 설치 (같은 자리에 교체) ----------
  if ($installed -eq $Version) {
    Write-Ok "이미 같은 버전: $Target"
  } else {
    New-Item -ItemType Directory -Force $AppDir | Out-Null
    if (Test-Path $Target) { Move-Item -Force $Target "$Target.old" }
    Copy-Item $src.FullName $Target
    if ((Get-ExeVersion $Target) -ne $Version) { throw "설치 후 버전이 다릅니다: $Target" }
    Write-Ok "설치: $Target"
    if (Test-Path "$Target.old") { Write-Host "    이전 실행 파일: $Target.old ($installed, 되돌릴 때 사용)" }
  }

  # ---------- 시스템 PATH ----------
  $path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
  if (($path -split ';' | ForEach-Object { $_.TrimEnd('\') }) -notcontains $AppDir.TrimEnd('\')) {
    [Environment]::SetEnvironmentVariable('Path', ($path.TrimEnd(';') + ';' + $AppDir), 'Machine')
    Write-Ok "시스템 PATH 에 추가: $AppDir (새로 연 콘솔부터)"
  } else {
    Write-Ok "시스템 PATH 에 이미 있음: $AppDir"
  }
  Write-Step "완료: $($Cfg.Name) $Version"
} finally {
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
