<#
.SYNOPSIS
  사내 저장소(S3)의 SQL Server 설치 미디어로 SQL Server 2019·2022 를 무인 설치하고 사내 표준으로 설정한다.
  (Windows Server, 관리자 권한. 서버마다 인스턴스 하나)

.DESCRIPTION
  1) 사전 확인: 관리자, 이미 설치된 인스턴스 없음, 재부팅 대기 없음, 데이터 드라이브(-Root)와 여유 공간
  2) <RepoUrl>/LATEST·SHA256SUMS 로 ISO(mssql-<메이저>-<빌드>-<에디션>-x64.iso)를 받아 SHA256 확인,
     마운트해 setup.exe 의 Microsoft 서명·빌드 확인
  3) 패치 함께 적용(slipstream): <PatchRepoUrl>/PATCHES.tsv 에서 미디어 빌드에 적용 가능한 최신 패치
     (기본 CU 경로: CU·CU-GDR, -PatchKind GDR 이면 GDR 경로)를 받아 SHA256·서명·파일 버전 확인 → setup 의 UpdateSource
  4) setup.exe 무인 설치 (구성 파일, 아래 사내 표준). sa 비밀번호는 무작위로 만들어 관리자만 읽는 파일에 남긴다
       <SecretDir>\sa-initial.txt   → dba-agent mssql_adopt 에 쓰고, 그 뒤 바꾸거나 sa 를 끈다
  5) 설치 뒤 설정: sp_configure(백업 압축·체크섬, 병렬 처리 기준 50, 임시 계획 최적화, 원격 DAC), TCP 고정 포트, (-Firewall) 방화벽
  6) 확인: 서비스 실행, 에디션 = -Edition, 버전 = 패치 빌드(또는 미디어 빌드), 혼합 인증, 포트 대기

  사내 표준 (MySQL 의 /opt·/data 규칙에 해당):
    프로그램   C:\Program Files\Microsoft SQL Server (기본 위치)
    데이터     <Root>\Data      로그 <Root>\Log      tempdb <Root>\TempDB      백업 <Root>\Backup
    시스템 DB·ERRORLOG  <Root>\MSSQL<nn>.<인스턴스>\MSSQL\   (<Root> 기본 D:\MSSQL, 데이터·로그·tempdb 모두 D:)
    인증       혼합 모드 (dba-agent 가 SQL 로그인으로 접속), sysadmin = BUILTIN\Administrators
    서비스     가상 계정 (NT Service\MSSQLSERVER 등), 엔진·에이전트 자동 시작, 즉시 파일 초기화 켬, SQL Browser 끔
    네트워크   TCP 켬(고정 포트 -Port, 기본 1433), 명명된 파이프 끔
    메모리     최대 = 전체 - max(4GB, 10%) (-MaxMemoryMB 로 지정), MAXDOP = setup 권장값
    tempdb     파일 수 = min(8, 논리 CPU), 각 -TempDbFileMB
    정렬       -Collation (기본 SQL_Latin1_General_CP1_CI_AS)

  에디션: Standard(볼륨 라이선스 ISO, 운영) / Developer(무료, 개발·시험 전용, Enterprise 기능 포함).
    Developer 서버에서 Standard 에 없는 기능을 썼는지: SELECT * FROM sys.dm_db_persisted_sku_features (DB 마다)

.EXAMPLE
  .\install-mssql.ps1 -RepoUrl https://<버킷>.s3.<리전>.amazonaws.com/windows/mssql2022 -Edition Standard
  .\install-mssql.ps1 -RepoUrl ... -Edition Developer -InstanceName DEV01 -Port 1433 -Firewall
  .\install-mssql.ps1 -RepoUrl ... -Edition Standard -NoPatch            # 미디어 빌드 그대로
  .\install-mssql.ps1 -RepoUrl ... -Edition Standard -DryRun             # 받기·검증·구성 파일까지 (설치 안 함)
#>
param(
  [Parameter(Mandatory = $true)][string]$RepoUrl,          # windows/mssql2019 또는 windows/mssql2022 (https 또는 로컬 폴더)
  [Parameter(Mandatory = $true)][ValidateSet('Standard', 'Developer')][string]$Edition,
  [string]$Build,                                          # 미디어 빌드 (기본 LATEST)
  [string]$PatchRepoUrl,                                   # 기본 <RepoUrl>-patch
  [ValidateSet('CU', 'GDR')][string]$PatchKind = 'CU',
  [string]$PatchKb,                                        # 특정 패치 (기본: 적용 가능한 최신)
  [switch]$NoPatch,
  [ValidatePattern('^[A-Za-z][A-Za-z0-9_]{0,15}$')][string]$InstanceName = 'MSSQLSERVER',
  [string]$Root = 'D:\MSSQL',
  [ValidateRange(1, 65535)][int]$Port = 1433,
  [string]$Collation = 'SQL_Latin1_General_CP1_CI_AS',
  [int]$MaxMemoryMB,
  [ValidateRange(8, 65536)][int]$TempDbFileMB = 512,
  [string]$SecretDir = 'C:\ProgramData\DBA\mssql',
  [switch]$Firewall,
  [switch]$KeepMedia,
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$RepoUrl = $RepoUrl.TrimEnd('/', '\')
if (-not $PatchRepoUrl) { $PatchRepoUrl = "$RepoUrl-patch" }
$PatchRepoUrl = $PatchRepoUrl.TrimEnd('/', '\')
$Root = $Root.TrimEnd('\')

function Write-Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Write-Ok($m)   { Write-Host "    [OK] $m" -ForegroundColor Green }
function Write-Warn2($m) { Write-Host "    [주의] $m" -ForegroundColor Yellow }
function Test-LocalRepo($u) { Test-Path -LiteralPath $u -PathType Container }
function Get-RepoText($base, $name) {
  if (Test-LocalRepo $base) { return [IO.File]::ReadAllText((Join-Path $base $name)) }
  $c = (Invoke-WebRequest "$base/$name" -UseBasicParsing).Content
  if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
  return $c
}
function Save-Verified($base, $name, $dest) {   # SHA256SUMS 로 확인하며 받기
  $sums = Get-RepoText $base 'SHA256SUMS'
  $expect = ($sums -split "`n" | Where-Object { $_ -match "\s$([regex]::Escape($name))\s*$" } | ForEach-Object { ($_ -split '\s+')[0] }) | Select-Object -First 1
  if (-not $expect) { throw "SHA256SUMS 에 $name 이 없습니다: $base" }
  Write-Host "    받기: $base/$name"
  if (Test-LocalRepo $base) { Copy-Item -LiteralPath (Join-Path $base $name) $dest } else { Invoke-WebRequest "$base/$name" -OutFile $dest -UseBasicParsing }
  $hash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $expect.ToLower()) { throw "SHA256 이 다릅니다: $name (기대 $expect, 실제 $hash)" }
  Write-Ok "SHA256 일치: $name"
}
function Assert-MicrosoftSigned($path) {
  $sig = Get-AuthenticodeSignature -FilePath $path
  if ($sig.Status -ne 'Valid') { throw "서명이 유효하지 않습니다 ($($sig.Status)): $path" }
  if ($sig.SignerCertificate.Subject -notmatch '(^|, )O="?Microsoft Corporation"?(,|$)') { throw "서명자가 Microsoft 가 아닙니다: $path" }
}
function ConvertTo-SqlBuild([string]$v) {   # 2022.0160.1000.06 → 16.0.1000.6
  if (-not $v) { return '' }
  $p = ($v -replace '\s.*$', '').Split('.') | ForEach-Object { [int]$_ }
  if ($p.Count -lt 4) { return '' }
  if ($p[0] -ge 2000) { return '{0}.{1}.{2}.{3}' -f [math]::Floor($p[1] / 10), ($p[1] % 10), $p[2], $p[3] }
  return '{0}.{1}.{2}.{3}' -f $p[0], $p[1], $p[2], $p[3]
}
function Get-FileBuild($path) {
  $vi = (Get-Item -LiteralPath $path).VersionInfo
  @((ConvertTo-SqlBuild $vi.FileVersion), (ConvertTo-SqlBuild $vi.ProductVersion)) | Where-Object { $_ }
}
function New-Password([int]$n = 32) {   # 대·소문자·숫자·기호를 모두 포함 (SQL Server 암호 정책). INI 에 문제 되는 " ; 는 쓰지 않음
  $sets = 'ABCDEFGHJKLMNPQRSTUVWXYZ', 'abcdefghijkmnopqrstuvwxyz', '23456789', '!#%*+-=?@^_'
  $all = -join $sets
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  $b = New-Object byte[] 4
  $pick = { param($s) $rng.GetBytes($b); $s[[BitConverter]::ToUInt32($b, 0) % $s.Length] }
  $chars = @(foreach ($s in $sets) { & $pick $s }) + @(for ($i = $sets.Count; $i -lt $n; $i++) { & $pick $all })
  -join ($chars | Sort-Object { $rng.GetBytes($b); [BitConverter]::ToUInt32($b, 0) })
}
function Set-AdminOnlyAcl($path) {
  & icacls.exe $path /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "권한 설정 실패: $path" }
}

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$problems = @()
function Fail-Or-Warn($m) { if ($DryRun) { Write-Warn2 "$m (-DryRun: 계속)"; $script:problems += $m } else { throw $m } }

# ---------- 1) 사전 확인 ----------
Write-Step "사전 확인 (인스턴스 $InstanceName, 에디션 $Edition, 데이터 $Root)"
if (-not $admin) { Fail-Or-Warn '관리자 권한으로 실행하세요' }
$inst = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL' -ErrorAction SilentlyContinue
$existing = @(if ($inst) { $inst.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { $_.Name } })
if ($existing.Count) { Fail-Or-Warn "이미 설치된 SQL Server 인스턴스가 있습니다: $($existing -join ', ') (서버마다 인스턴스 하나)" } else { Write-Ok '설치된 인스턴스 없음' }
$pending = @()
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pending += 'CBS' }
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pending += 'WindowsUpdate' }
if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations) { $pending += 'PendingFileRename' }
if ($pending.Count) { Fail-Or-Warn "재부팅 대기 중입니다 ($($pending -join ', ')) — 재부팅 뒤 다시 실행" } else { Write-Ok '재부팅 대기 없음' }
$qual = Split-Path $Root -Qualifier
if (-not (Test-Path "$qual\")) { throw "데이터 드라이브가 없습니다: $qual" }
$free = (Get-PSDrive $qual.TrimEnd(':')).Free
if ($free -lt 20GB) { Fail-Or-Warn "$qual 여유 공간이 20GB 보다 적습니다: $([math]::Round($free / 1GB)) GB" } else { Write-Ok "$qual 여유 $([math]::Round($free / 1GB)) GB" }

# ---------- 2) 미디어 ----------
if (-not $Build) { $Build = (Get-RepoText $RepoUrl 'LATEST').Trim() }
$major = switch -Regex ($Build) { '^15\.0\.' { '2019' } '^16\.0\.' { '2022' } default { throw "지원하지 않는 빌드: $Build (2019 = 15.0, 2022 = 16.0)" } }
$nn = @{ '2019' = '15'; '2022' = '16' }[$major]
$iso = "mssql-$major-$Build-$($Edition.ToLower())-x64.iso"
$work = Join-Path $Root "install\$PID"
New-Item -ItemType Directory -Force $work | Out-Null
if (-not $DryRun) { Set-AdminOnlyAcl $work }   # 구성 파일에 sa 비밀번호가 잠시 들어감
$mountedIso = $null
try {
  Write-Step "미디어: SQL Server $major $Edition $Build"
  $isoPath = Join-Path $work $iso
  Save-Verified $RepoUrl $iso $isoPath

  # ---------- 3) 패치 (slipstream) ----------
  $patch = $null
  if ($NoPatch) { Write-Step '패치: 적용 안 함 (-NoPatch)' } else {
    Write-Step "패치: $PatchRepoUrl ($PatchKind 경로)"
    $rows = @((Get-RepoText $PatchRepoUrl 'PATCHES.tsv') -split "`n" | Where-Object { $_.Trim() -and -not $_.StartsWith('#') } | ForEach-Object {
      $c = $_.TrimEnd("`r").Split("`t")
      [pscustomobject]@{ File = $c[0]; Kb = $c[1]; Kind = $c[2]; Build = $c[3]; Level = $c[4]; From = $c[5]; To = $c[6] }
    })
    $kinds = if ($PatchKind -eq 'CU') { @('CU', 'CU-GDR') } else { @('GDR') }
    $cand = @($rows | Where-Object { $kinds -contains $_.Kind -and [version]$_.From -le [version]$Build -and [version]$Build -le [version]$_.To -and [version]$_.Build -gt [version]$Build })
    if ($PatchKb) { $cand = @($cand | Where-Object { $_.Kb -eq $PatchKb }); if (-not $cand.Count) { throw "$PatchKb 는 PATCHES.tsv 에 없거나 미디어 빌드 $Build 에 적용할 수 없습니다 ($PatchKind 경로)" } }
    $patch = $cand | Sort-Object { [version]$_.Build } | Select-Object -Last 1
    if (-not $patch) { Write-Warn2 "미디어 빌드 $Build 에 적용할 $PatchKind 경로 패치가 없습니다 → 미디어 빌드로 설치" } else {
      $upd = Join-Path $work 'updates'
      New-Item -ItemType Directory -Force $upd | Out-Null
      $pexe = Join-Path $upd $patch.File
      Save-Verified $PatchRepoUrl $patch.File $pexe
      Assert-MicrosoftSigned $pexe
      if ((Get-FileBuild $pexe) -notcontains $patch.Build) { throw "패치 파일 버전이 PATCHES.tsv 의 빌드($($patch.Build))와 다릅니다: $($patch.File)" }
      Write-Ok "패치: $($patch.Kb) $($patch.Level) → $($patch.Build) (서명·파일 버전 확인)"
    }
  }

  # ISO 마운트, setup.exe 확인
  $img = Mount-DiskImage -ImagePath $isoPath -Access ReadOnly -PassThru
  $mountedIso = $isoPath
  $drive = $null
  for ($i = 0; $i -lt 30 -and -not $drive; $i++) { $drive = ($img | Get-Volume -ErrorAction SilentlyContinue).DriveLetter; if (-not $drive) { Start-Sleep -Milliseconds 500 } }   # 마운트 직후엔 드라이브 문자가 늦게 붙기도 함
  if (-not $drive) { throw 'ISO 를 마운트했지만 드라이브 문자가 붙지 않았습니다' }
  $setup = "${drive}:\setup.exe"
  if (-not (Test-Path $setup)) { throw 'ISO 에 setup.exe 가 없습니다' }
  Assert-MicrosoftSigned $setup
  if ((Get-FileBuild $setup) -notcontains $Build) { throw "setup.exe 버전이 미디어 빌드($Build)와 다릅니다" }
  Write-Ok "ISO 마운트 ${drive}: (setup.exe 서명·빌드 확인)"

  # ---------- 4) 구성 파일 ----------
  $cpu = [Environment]::ProcessorCount
  $memMB = [int]((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
  if (-not $MaxMemoryMB) { $MaxMemoryMB = [math]::Max(2048, $memMB - [math]::Max(4096, [int]($memMB * 0.1))) }
  $svcName = if ($InstanceName -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { "MSSQL`$$InstanceName" }
  $agtName = if ($InstanceName -eq 'MSSQLSERVER') { 'SQLSERVERAGENT' } else { "SQLAgent`$$InstanceName" }
  $dirs = [ordered]@{ Data = "$Root\Data"; Log = "$Root\Log"; TempDB = "$Root\TempDB"; Backup = "$Root\Backup" }
  $sa = New-Password
  $opts = [ordered]@{
    ACTION = 'Install'; FEATURES = 'SQLENGINE'; INSTANCENAME = $InstanceName; INSTANCEID = $InstanceName
    QUIET = 'True'; IACCEPTSQLSERVERLICENSETERMS = 'True'; SUPPRESSPRIVACYSTATEMENTNOTICE = 'True'; INDICATEPROGRESS = 'False'
    UpdateEnabled = $(if ($patch) { 'True' } else { 'False' })
    SQLCOLLATION = $Collation; SECURITYMODE = 'SQL'; SQLSYSADMINACCOUNTS = 'BUILTIN\Administrators'
    SQLSVCACCOUNT = "NT Service\$svcName"; SQLSVCSTARTUPTYPE = 'Automatic'; SQLSVCINSTANTFILEINIT = 'True'
    AGTSVCACCOUNT = "NT Service\$agtName"; AGTSVCSTARTUPTYPE = 'Automatic'; BROWSERSVCSTARTUPTYPE = 'Disabled'
    TCPENABLED = '1'; NPENABLED = '0'
    INSTALLSQLDATADIR = $Root; SQLUSERDBDIR = $dirs.Data; SQLUSERDBLOGDIR = $dirs.Log; SQLBACKUPDIR = $dirs.Backup
    SQLTEMPDBDIR = $dirs.TempDB; SQLTEMPDBLOGDIR = $dirs.TempDB
    SQLTEMPDBFILECOUNT = [string][math]::Min(8, $cpu); SQLTEMPDBFILESIZE = [string]$TempDbFileMB; SQLTEMPDBLOGFILESIZE = [string]$TempDbFileMB
    SQLMAXMEMORY = [string]$MaxMemoryMB; SQLMINMEMORY = '0'; USESQLRECOMMENDEDMEMORYLIMITS = 'False'
  }
  if ($patch) { $opts['UpdateSource'] = $upd }
  $conf = Join-Path $work 'ConfigurationFile.ini'
  $text = "; install-mssql.ps1 $(Get-Date -Format s)`r`n[OPTIONS]`r`n" + (($opts.GetEnumerator() | ForEach-Object { '{0}="{1}"' -f $_.Key, $_.Value }) -join "`r`n") + "`r`n"
  # -DryRun 은 sa 비밀번호를 쓰지 않음 (작업 폴더 권한을 제한하지 않으므로)
  [IO.File]::WriteAllText($conf, $(if ($DryRun) { $text } else { $text + "SAPWD=`"$sa`"`r`n" }), [Text.Encoding]::Unicode)
  Write-Step '구성 파일 (SAPWD 는 표시 안 함)'
  $text -split "`r`n" | Where-Object { $_ -match '=' } | ForEach-Object { Write-Host "    $_" }
  Write-Host "    메모리: 전체 $memMB MB → 최대 $MaxMemoryMB MB, CPU $cpu → tempdb 파일 $([math]::Min(8, $cpu))개"

  if ($DryRun) {
    Write-Step "받기·검증·구성 파일까지 끝 (-DryRun: 설치하지 않음)$(if ($problems.Count) { " — 실제 설치 때 막힐 것: $($problems -join ' / ')" })"
    return
  }

  # ---------- 5) 설치 ----------
  foreach ($d in $dirs.Values) { New-Item -ItemType Directory -Force $d | Out-Null }
  New-Item -ItemType Directory -Force $SecretDir | Out-Null
  Set-AdminOnlyAcl $SecretDir
  $saFile = Join-Path $SecretDir 'sa-initial.txt'
  [IO.File]::WriteAllText($saFile, "$sa`r`n")   # 설치 전에 남김 (설치가 끝나고 스크립트가 멈춰도 잃지 않도록)
  Write-Step "setup.exe 실행 (수십 분 걸릴 수 있음)"
  $p = Start-Process -FilePath $setup -ArgumentList "/ConfigurationFile=`"$conf`"" -Wait -PassThru -NoNewWindow
  Remove-Item $conf -Force
  $summary = "$env:ProgramFiles\Microsoft SQL Server\${nn}0\Setup Bootstrap\Log\Summary.txt"
  if (Test-Path $summary) { Get-Content $summary -TotalCount 12 | ForEach-Object { Write-Host "    $_" } }
  $reboot = $p.ExitCode -eq 3010
  if ($p.ExitCode -ne 0 -and -not $reboot) { throw "setup.exe 실패 (종료 코드 $($p.ExitCode)). 로그: $summary" }
  Write-Ok "setup.exe 종료 코드 $($p.ExitCode)$(if ($reboot) { ' (재부팅 필요)' })"

  # ---------- 6) 설치 뒤 설정 ----------
  $server = if ($InstanceName -eq 'MSSQLSERVER') { 'localhost' } else { "localhost\$InstanceName" }
  function Invoke-Sql($q, [switch]$Scalar) {
    $cn = New-Object System.Data.SqlClient.SqlConnection "Server=$server;Database=master;Integrated Security=SSPI;Connect Timeout=30"
    $cn.Open()
    try { $cmd = $cn.CreateCommand(); $cmd.CommandText = $q; $cmd.CommandTimeout = 120; if ($Scalar) { $cmd.ExecuteScalar() } else { $cmd.ExecuteNonQuery() | Out-Null } } finally { $cn.Close() }
  }
  Write-Step '설정 (sp_configure)'
  Invoke-Sql @"
EXEC sp_configure 'show advanced options', 1; RECONFIGURE;
EXEC sp_configure 'backup compression default', 1;
EXEC sp_configure 'backup checksum default', 1;
EXEC sp_configure 'cost threshold for parallelism', 50;
EXEC sp_configure 'optimize for ad hoc workloads', 1;
EXEC sp_configure 'remote admin connections', 1;
RECONFIGURE;
"@
  Write-Ok '백업 압축·체크섬 기본, 병렬 처리 기준 50, 임시 계획 최적화, 원격 DAC'

  # TCP 고정 포트 (IPAll)
  $instId = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL').$InstanceName
  $tcp = "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$instId\MSSQLServer\SuperSocketNetLib\Tcp\IPAll"
  $cur = Get-ItemProperty $tcp
  if ($cur.TcpPort -ne "$Port" -or $cur.TcpDynamicPorts) {
    Set-ItemProperty $tcp -Name TcpPort -Value "$Port"
    Set-ItemProperty $tcp -Name TcpDynamicPorts -Value ''
    Restart-Service $svcName -Force
    Start-Service $agtName -ErrorAction SilentlyContinue
    Write-Ok "TCP 고정 포트 $Port (서비스 재시작)"
  } else { Write-Ok "TCP 포트 $Port" }
  if ($Firewall) {
    $rule = "SQL Server ($InstanceName) TCP $Port"
    if (-not (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue)) { New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort $Port -Action Allow | Out-Null }
    Write-Ok "방화벽 규칙: $rule"
  }

  # ---------- 7) 확인 ----------
  Write-Step '확인'
  $want = if ($patch) { $patch.Build } else { $Build }
  $ed = Invoke-Sql "SELECT CONVERT(nvarchar(128), SERVERPROPERTY('Edition'))" -Scalar
  $ver = Invoke-Sql "SELECT CONVERT(nvarchar(128), SERVERPROPERTY('ProductVersion'))" -Scalar
  $lvl = Invoke-Sql "SELECT CONVERT(nvarchar(128), SERVERPROPERTY('ProductUpdateLevel'))" -Scalar
  $mixed = Invoke-Sql "SELECT CONVERT(int, SERVERPROPERTY('IsIntegratedSecurityOnly'))" -Scalar
  $bad = @()
  if ($ed -notlike "$Edition Edition*") { $bad += "에디션 $ed (기대 $Edition — 미디어 확인, Evaluation 이면 제품 키 없음)" }
  if ($ver -ne $want) { $bad += "버전 $ver (기대 $want)" }
  if ($mixed -ne 0) { $bad += '혼합 인증이 아님' }
  if ((Get-Service $svcName).Status -ne 'Running') { $bad += "서비스 $svcName 가 실행 중이 아님" }
  if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)) { $bad += "포트 $Port 대기 없음" }
  if ($bad.Count) { throw "설치 뒤 확인 실패: $($bad -join ' / ')" }
  Write-Ok "$ed $ver ($lvl), 혼합 인증, $svcName 실행 중, TCP $Port"

  # sqlcmd·bcp: setup 이 공유 구성 요소(ODBC Driver 17 + 명령줄 도구)로 함께 설치하고 시스템 PATH 에 넣는다.
  #   이 스크립트를 실행한 셸은 설치 전 PATH 를 그대로 갖고 있어 PATH 대신 전체 경로로 확인한다.
  #   없어도 DB 는 정상이므로 실패로 치지 않고 알리기만 한다.
  $toolDir = @('170', '180') | ForEach-Object { "$env:ProgramFiles\Microsoft SQL Server\Client SDK\ODBC\$_\Tools\Binn" } |
    Where-Object { Test-Path (Join-Path $_ 'SQLCMD.EXE') } | Select-Object -First 1
  if (-not $toolDir) {
    Write-Warn2 'sqlcmd 가 없습니다 (Client SDK\ODBC\<버전>\Tools\Binn). 필요하면 Microsoft Command Line Utilities 를 따로 설치'
  } else {
    $sqlcmd = Join-Path $toolDir 'SQLCMD.EXE'
    $sqlcmdVer = (Get-Item $sqlcmd).VersionInfo.ProductVersion -replace '\s.*$', ''
    $out = & $sqlcmd -S $server -E -C -b -h -1 -W -Q 'SET NOCOUNT ON; SELECT 1' 2>&1
    $inPath = ([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';' | ForEach-Object { $_.TrimEnd('\') }) -contains $toolDir.TrimEnd('\')
    if ($LASTEXITCODE -eq 0 -and ($out | Out-String).Trim() -eq '1') {
      Write-Ok "sqlcmd $sqlcmdVer 접속 확인 ($sqlcmd)$(if (-not $inPath) { ' — 시스템 PATH 에는 없음' })"
    } else {
      Write-Warn2 "sqlcmd 로 접속하지 못했습니다: $(($out | Out-String).Trim())"
    }
    if (-not $inPath) { Write-Warn2 "시스템 PATH 에 $toolDir 가 없습니다 → sqlcmd 는 전체 경로로 실행" }
  }
  Write-Host ''
  Write-Host "설치 완료: $server (TCP $Port)$(if ($reboot) { ' — 재부팅 필요 (setup 종료 코드 3010)' })"
  Write-Host "  sa 초기 비밀번호: $saFile (관리자·SYSTEM 만 읽음) → dba-agent mssql_adopt 에 쓰고 바꾸거나 sa 를 끌 것"
  Write-Host "  데이터 $($dirs.Data), 로그 $($dirs.Log), tempdb $($dirs.TempDB), 백업 $($dirs.Backup)"
  if ($toolDir) { Write-Host "  sqlcmd·bcp: $toolDir — 새로 연 셸에서 PATH 로 실행됨 (이 셸은 설치 전 PATH 라 sqlcmd 를 못 찾음)" }
  if ($Edition -eq 'Developer') { Write-Host '  Developer: 운영(Standard)에 없는 기능 사용 여부는 DB 마다 SELECT * FROM sys.dm_db_persisted_sku_features' }
} finally {
  if ($mountedIso) { Dismount-DiskImage -ImagePath $mountedIso -ErrorAction SilentlyContinue | Out-Null }
  if (Test-Path (Join-Path $work 'ConfigurationFile.ini')) { Remove-Item (Join-Path $work 'ConfigurationFile.ini') -Force }
  if (-not $KeepMedia) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue } else { Write-Host "  미디어 남김: $work" }
}
