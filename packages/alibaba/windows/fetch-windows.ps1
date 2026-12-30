<#
.SYNOPSIS
  Alibaba Cloud CLI(aliyun) / ossutil 2 의 Windows zip 을 받아 검증하고 사내 저장소 디렉터리에 넣는다.

.DESCRIPTION
  - aliyun-cli3 : https://github.com/aliyun/aliyun-cli/releases/download/v<버전>/aliyun-cli-windows-<버전>-amd64.zip
                  검증: 같은 릴리스의 SHASUMS256.txt. 버전 미지정 시 정식 릴리스 중 파일이 있는 최신 2개.
  - ossutil2    : https://gosspublic.alicdn.com/ossutil/v2/<버전>/ossutil-<버전>-windows-amd64.zip
                  검증: 공식 설치 문서의 SHA256 을 기록한 packages/alibaba/ossutil2/ossutil-SHA256SUMS (Linux RPM 과 같은 파일).
                  버전 미지정 시 그 파일에 Windows 값이 있는 버전 전부 (없는 버전은 받지 않음).
  - 두 실행 파일 모두 코드 서명이 없어 체크섬으로만 확인하고, zip 안의 exe 와 버전 출력도 확인한다.
  - zip 은 바꾸지 않는다. 이름만 사내 규칙으로 정리:
      aliyun-cli-windows-3.7.6-amd64.zip  → aliyun-cli-3.7.6-x86_64.zip
      ossutil-2.4.1-windows-amd64.zip     → ossutil-2.4.1-x86_64.zip
  - SHA256SUMS, LATEST 를 다시 만든다 (설치 스크립트가 이 값으로 검증). 공용 함수: windows/msi-lib.ps1

  결과 (S3 의 windows/<저장소> 에 그대로 올림: auto/publish-s3.sh windows <저장소>):
    dist/windows/aliyun-cli3/  aliyun-cli-<버전>-x86_64.zip, SHA256SUMS, LATEST
    dist/windows/ossutil2/     ossutil-<버전>-x86_64.zip,    SHA256SUMS, LATEST

.EXAMPLE
  .\packages\alibaba\windows\fetch-windows.ps1                     # 두 저장소 모두
  .\packages\alibaba\windows\fetch-windows.ps1 aliyun-cli3 3.7.6   # 버전 지정
#>
param(
  [ValidateSet('all', 'aliyun-cli3', 'ossutil2')][string]$Repo = 'all',
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Versions
)
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')
$ProgressPreference = 'SilentlyContinue'
$OssSums = Join-Path $Root 'packages\alibaba\ossutil2\ossutil-SHA256SUMS'

$Repos = [ordered]@{
  'aliyun-cli3' = @{
    Asset = { param($v) "aliyun-cli-windows-$v-amd64.zip" }
    Url   = { param($v) "https://github.com/aliyun/aliyun-cli/releases/download/v$v/aliyun-cli-windows-$v-amd64.zip" }
    Exe   = 'aliyun.exe'; Prefix = 'aliyun-cli-'; Suffix = '-x86_64.zip'
  }
  'ossutil2' = @{
    Asset = { param($v) "ossutil-$v-windows-amd64.zip" }
    Url   = { param($v) "https://gosspublic.alicdn.com/ossutil/v2/$v/ossutil-$v-windows-amd64.zip" }
    Exe   = 'ossutil.exe'; Prefix = 'ossutil-'; Suffix = '-x86_64.zip'
  }
}

function Get-Text($url) {
  $c = (Invoke-WebRequest $url -UseBasicParsing).Content
  if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
  return $c
}
# 기대 SHA256 (없으면 throw)
function Get-ExpectedHash($r, $v, $asset) {
  $text = if ($r -eq 'aliyun-cli3') { Get-Text "https://github.com/aliyun/aliyun-cli/releases/download/v$v/SHASUMS256.txt" } else { [IO.File]::ReadAllText($OssSums) }
  $h = $text -split "`n" | Where-Object { $_ -match "^\s*([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($asset))\s*$" } |
    ForEach-Object { ($_.Trim() -split '\s+')[0].ToLower() } | Select-Object -First 1
  if (-not $h) {
    if ($r -eq 'ossutil2') { throw "ossutil-SHA256SUMS 에 $asset 이 없습니다. 공식 설치 문서의 SHA256 을 확인해 추가하세요: $OssSums" }
    throw "SHASUMS256.txt 에 $asset 이 없습니다"
  }
  return $h
}
function Get-AutoVersions($r, $cfg) {
  if ($r -eq 'ossutil2') {
    return @([IO.File]::ReadAllText($OssSums) -split "`n" | Where-Object { $_ -match '  ossutil-(\d+\.\d+\.\d+)-windows-amd64\.zip\s*$' } |
      ForEach-Object { $Matches[1] } | Sort-Object -Unique { [version]$_ })
  }
  $rels = Invoke-RestMethod 'https://api.github.com/repos/aliyun/aliyun-cli/releases?per_page=20' -UseBasicParsing -Headers @{ 'User-Agent' = 'rpmbuilder' }
  $want = @()
  foreach ($v in @($rels | Where-Object { -not $_.prerelease -and -not $_.draft } | ForEach-Object { $_.tag_name -replace '^v', '' } |
                   Where-Object { $_ -match '^3\.\d+\.\d+$' } | Sort-Object -Descending { [version]$_ })) {
    if (Test-Url (& $cfg.Url $v)) { $want = @($v) + $want } else { Write-Host "    $v : 파일 없음 (건너뜀)" }
    if ($want.Count -eq 2) { break }
  }
  return $want
}

function Save-VerifiedZip($r, $cfg, $v, $out) {
  $asset = & $cfg.Asset $v
  $dest = Join-Path $out "$($cfg.Prefix)$v$($cfg.Suffix)"
  $tmp = "$dest.part.zip"     # Expand-Archive(PowerShell 5.1)는 .zip 확장자만 받음
  $url = & $cfg.Url $v
  Write-Step (Split-Path $dest -Leaf)
  $expect = Get-ExpectedHash $r $v $asset
  Write-Host "    다운로드: $url"
  Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
  $x = "$dest.x"
  try {
    $hash = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
    if ($hash -ne $expect) { throw "SHA256 이 다릅니다: 기대 $expect, 실제 $hash" }
    Write-Ok "SHA256 일치 ($(if ($r -eq 'ossutil2') { '공식 문서 값' } else { '릴리스 SHASUMS256.txt' }))"
    # zip 안의 exe 와 버전
    Expand-Archive -LiteralPath $tmp -DestinationPath $x -Force
    $exe = Get-ChildItem $x -Recurse -Filter $cfg.Exe | Select-Object -First 1
    if (-not $exe) { throw "zip 에 $($cfg.Exe) 가 없습니다" }
    $ver = (& $exe.FullName version 2>&1 | Select-Object -First 1 | Out-String).Trim()
    if ($ver -ne $v) { throw "$($cfg.Exe) 버전이 다릅니다: $ver (기대: $v)" }
    Write-Ok "$($cfg.Exe) 버전 $ver"
    if (Test-Path $dest) {
      if ((Get-FileHash $dest -Algorithm SHA256).Hash.ToLower() -ne $hash) { throw "같은 이름의 다른 파일이 이미 있습니다: $dest (확인 후 직접 지우고 다시 실행)" }
      Write-Ok '이미 있음 (같은 파일)'
    } else {
      Move-Item $tmp $dest
      Write-Ok "저장: $dest ($([math]::Round((Get-Item $dest).Length / 1MB)) MB)"
    }
  } finally {
    Remove-Item $tmp -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $x -ErrorAction SilentlyContinue
  }
}

$targets = if ($Repo -eq 'all') { @($Repos.Keys) } else { @($Repo) }
$want0 = @($Versions | Where-Object { $_ })
if ($want0.Count -and $targets.Count -gt 1) { throw '버전을 지정할 때는 저장소도 지정하세요 (aliyun-cli3 또는 ossutil2).' }

foreach ($r in $targets) {
  $cfg = $Repos[$r]
  $out = Join-Path $Root "dist\windows\$r"
  New-Item -ItemType Directory -Force $out | Out-Null
  Write-Step "[$r] 받을 버전 확인"
  $want = $want0
  if ($want.Count -eq 0) {
    $want = @(Get-AutoVersions $r $cfg)
    if ($want.Count -eq 0) { throw "[$r] 받을 수 있는 버전이 없습니다." }
    Write-Ok "자동 선택: $($want -join ', ')"
  }
  foreach ($v in $want) { Save-VerifiedZip $r $cfg $v $out }
  Update-RepoIndex -Dir $out -Prefix $cfg.Prefix -Suffix $cfg.Suffix
}
