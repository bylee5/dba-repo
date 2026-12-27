<#
.SYNOPSIS
  SQL Server 패치(CU·GDR·CU+GDR) 설치 파일을 받아 검증하고 사내 저장소 폴더(dist/windows/mssql<메이저>-patch)에 넣는다.

.DESCRIPTION
  - 원본: Microsoft 다운로드 (KB 문서의 링크). 주소가 패치마다 달라 자동으로 찾지 않는다: KB 문서에서 주소·빌드·적용 범위를 옮겨 넣는다.
  - 확인: Authenticode 서명(유효, O=Microsoft Corporation) + 파일 버전 = -Build + 빌드 번호와 종류(-Kind)의 경로 일치.
  - 설치 파일은 바꾸지 않는다. 이름은 SQLServer<메이저>-<KB>-x64.exe.
  - 패치 목록 PATCHES.tsv(같은 KB 는 바꿔 씀), SHA256SUMS, LATEST(가장 최근 공개된 KB)를 다시 만든다.
    dba-agent 의 mssql_patch 가 이 값으로 고르고 검증한다 (dbaagent docs/mssql-patch.md).
  - 올리기: bash auto/publish-s3.sh windows mssql<메이저>-patch   (빌드 서버, PATCHES.tsv 도 함께 올라감)

  경로(브랜치): 빌드 세 번째 자리 4000 미만 = GDR 경로(RTM + 보안 패치), 4000 이상 = CU 경로.
    GDR    : GDR 경로 보안 패치 (예: 16.0.1140.6)
    CU     : 누적 업데이트 (예: 16.0.4175.1, CU19)
    CU-GDR : CU 경로 보안 패치 (예: 16.0.4185.3, CU19+GDR)

.EXAMPLE
  .\packages\mssql\windows\fetch-mssql-patch.ps1 -Major 2022 -Kb KB5xxxxxx -Kind CU `
      -Url https://download.microsoft.com/.../SQLServer2022-KB5xxxxxx-x64.exe `
      -Build 16.0.4175.1 -Level CU19 -AppliesFrom 16.0.1000.6 -AppliesTo 16.0.4174.9 -Released 2026-05-15

  # 이미 받은 파일 (-File), 다른 결과 폴더 (-OutDir)
  .\packages\mssql\windows\fetch-mssql-patch.ps1 -Major 2022 -Kb KB5xxxxxx -Kind GDR -File .\SQLServer2022-KB5xxxxxx-x64.exe ...
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('2019', '2022')][string]$Major,
  [Parameter(Mandatory = $true)][ValidatePattern('^KB\d{6,8}$')][string]$Kb,
  [Parameter(Mandatory = $true)][ValidateSet('CU', 'GDR', 'CU-GDR')][string]$Kind,
  [string]$Url,
  [string]$File,
  [Parameter(Mandatory = $true)][string]$Build,
  [Parameter(Mandatory = $true)][string]$Level,
  [Parameter(Mandatory = $true)][string]$AppliesFrom,
  [Parameter(Mandatory = $true)][string]$AppliesTo,
  [Parameter(Mandatory = $true)][ValidatePattern('^\d{4}-\d{2}-\d{2}$')][string]$Released,
  [string]$OutDir
)
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')

$Repo = "mssql$Major-patch"
if (-not $OutDir) { $OutDir = Join-Path $Root "dist\windows\$Repo" }
$Prefix = @{ '2019' = '15.0'; '2022' = '16.0' }[$Major]
$Name = "SQLServer$Major-$Kb-x64.exe"

# ---------- 인자 확인 ----------
function Test-Build([string]$v, [string]$what) {
  if ($v -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw "$what 형식이 아닙니다 (예: $Prefix.4175.1): $v" }
  if (-not $v.StartsWith("$Prefix.")) { throw "$what 가 SQL Server $Major($Prefix.x) 빌드가 아닙니다: $v" }
}
function Get-Branch([string]$v) { if ([int]($v.Split('.')[2]) -ge 4000) { 'CU' } else { 'GDR' } }
Test-Build $Build '-Build'; Test-Build $AppliesFrom '-AppliesFrom'; Test-Build $AppliesTo '-AppliesTo'
if ([version]$AppliesFrom -gt [version]$AppliesTo) { throw "-AppliesFrom($AppliesFrom) 가 -AppliesTo($AppliesTo) 보다 큽니다" }
if ([version]$AppliesTo -ge [version]$Build) { throw "-AppliesTo($AppliesTo) 는 -Build($Build) 보다 낮아야 합니다" }
$want = if ($Kind -eq 'GDR') { 'GDR' } else { 'CU' }
if ((Get-Branch $Build) -ne $want) { throw "-Kind $Kind 인데 빌드 $Build 는 $(Get-Branch $Build) 경로입니다 (세 번째 자리 4000 이상 = CU 경로)" }
if ($Level -match '\s') { throw "-Level 에 공백을 넣지 마세요: $Level" }
if ([bool]$Url -eq [bool]$File) { throw '-Url 과 -File 중 하나만 주세요' }
if ($Url -and $Url -notmatch '^https://([a-z0-9-]+\.)*(microsoft\.com|windowsupdate\.com)/') { throw "Microsoft 주소가 아닙니다: $Url" }

# SQL Server 실행 파일의 버전 정보는 2022.160.4175.1 형식 → 16.0.4175.1 로 맞춤
function ConvertTo-SqlBuild([string]$v) {
  if (-not $v) { return '' }
  $p = ($v -replace '\s.*$', '').Split('.') | ForEach-Object { [int]$_ }
  if ($p.Count -lt 4) { return '' }
  if ($p[0] -ge 2000) { return '{0}.{1}.{2}.{3}' -f [math]::Floor($p[1] / 10), ($p[1] % 10), $p[2], $p[3] }
  return '{0}.{1}.{2}.{3}' -f $p[0], $p[1], $p[2], $p[3]
}

New-Item -ItemType Directory -Force $OutDir | Out-Null
$dest = Join-Path $OutDir $Name
$tmp = "$dest.part"
try {
  # ---------- 받기 ----------
  if ($Url) {
    Write-Step "다운로드: $Url"
    Invoke-WebRequest -Uri $Url -OutFile $tmp -UseBasicParsing
  } else {
    Write-Step "파일: $File"
    Copy-Item -LiteralPath $File -Destination $tmp -Force
  }

  # ---------- 1) 코드 서명 ----------
  $sig = Get-AuthenticodeSignature -FilePath $tmp
  if ($sig.Status -ne 'Valid') { throw "서명이 유효하지 않습니다 ($($sig.Status))" }
  if ($sig.SignerCertificate.Subject -notmatch '(^|, )O="?Microsoft Corporation"?(,|$)') { throw "서명자가 Microsoft 가 아닙니다: $($sig.SignerCertificate.Subject)" }
  Write-Ok "서명 유효: $($sig.SignerCertificate.GetNameInfo('SimpleName', $false)) (만료 $($sig.SignerCertificate.NotAfter.ToString('yyyy-MM-dd')))"

  # ---------- 2) 파일 버전 = 빌드 ----------
  $vi = (Get-Item -LiteralPath $tmp).VersionInfo
  $got = @((ConvertTo-SqlBuild $vi.FileVersion), (ConvertTo-SqlBuild $vi.ProductVersion)) | Where-Object { $_ }
  if ($got -notcontains $Build) { throw "파일 버전이 -Build 와 다릅니다: 파일 $($vi.FileVersion) / 제품 $($vi.ProductVersion) (기대 $Build)" }
  Write-Ok "파일 버전: $($vi.FileVersion) = $Build ($Kind, $Level)"

  # ---------- 3) 저장 (같은 이름의 다른 파일은 덮어쓰지 않음) ----------
  $hash = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
  if (Test-Path $dest) {
    if ((Get-FileHash $dest -Algorithm SHA256).Hash.ToLower() -ne $hash) { throw "같은 이름의 다른 파일이 이미 있습니다: $dest (확인 후 직접 지우고 다시 실행)" }
    Remove-Item $tmp; Write-Ok '이미 있음 (같은 파일)'
  } else {
    Move-Item $tmp $dest
    Write-Ok "저장: $dest ($([math]::Round((Get-Item $dest).Length / 1MB)) MB)"
  }
} finally {
  if (Test-Path $tmp) { Remove-Item $tmp -Force }
}

# ---------- PATCHES.tsv (KB 하나에 한 줄, 같은 KB 는 바꿔 씀) ----------
$header = "# file`tkb`tkind`tbuild`tlevel`tapplies_from`tapplies_to`treleased"
$pf = Join-Path $OutDir 'PATCHES.tsv'
$rows = @()
if (Test-Path $pf) {
  $rows = @(Get-Content $pf | Where-Object { $_ -and -not $_.StartsWith('#') } | Where-Object { $_.Split("`t")[1] -ne $Kb })
}
$rows += ($Name, $Kb, $Kind, $Build, $Level, $AppliesFrom, $AppliesTo, $Released) -join "`t"
# 파일이 없는 줄은 뺌 (직접 지운 파일)
$rows = @($rows | Where-Object { Test-Path (Join-Path $OutDir $_.Split("`t")[0]) })
$rows = @($rows | Sort-Object { $_.Split("`t")[7] }, { [version]$_.Split("`t")[3] })
[IO.File]::WriteAllText($pf, ((@($header) + $rows) -join "`n") + "`n")

# ---------- SHA256SUMS, LATEST ----------
$lines = $rows | ForEach-Object {
  $f = $_.Split("`t")[0]
  "{0}  {1}" -f (Get-FileHash (Join-Path $OutDir $f) -Algorithm SHA256).Hash.ToLower(), $f
}
[IO.File]::WriteAllText((Join-Path $OutDir 'SHA256SUMS'), (($lines -join "`n") + "`n"))
$latest = $rows[-1].Split("`t")[1]
[IO.File]::WriteAllText((Join-Path $OutDir 'LATEST'), "$latest`n")
Write-Step "PATCHES.tsv ($($rows.Count) 개), LATEST = $latest"
$rows | ForEach-Object { Write-Host "    $_" }
Write-Host ''
Write-Host "다음: 빌드 서버에서  bash auto/publish-s3.sh windows $Repo   ($OutDir 를 dist/windows/$Repo 로 복사)"
