<#
.SYNOPSIS
  SQL Server 설치 미디어(ISO)를 검증하고 사내 저장소 폴더(dist/windows/mssql<메이저>)에 넣는다.

.DESCRIPTION
  - 원본 (사람이 받아 둔 ISO 를 -File 로 넣음. 받을 때 로그인이 필요해 자동으로 받지 않는다):
      Standard  : Microsoft 볼륨 라이선스(VLSC/Microsoft 365 관리 센터) ISO. 제품 키가 미디어에 들어 있다(x64\DefaultSetup.ini 의 PID).
                  → 미디어가 곧 라이선스 정보이므로 git 에 넣지 않고 비공개 S3 저장소에만 둔다. 이 스크립트는 키를 출력하지 않는다.
      Developer : Microsoft 무료 Developer 에디션 (설치 도우미 SQL20xx-SSEI-Dev.exe 의 "미디어 다운로드" → ISO). 개발·시험 전용
      ※ "Standard Developer" 에디션은 SQL Server 2025 부터 있다. 2019·2022 의 무료 개발용은 Developer(Enterprise 기능 포함) 뿐.
  - 확인: ISO 를 마운트해 setup.exe 의 Authenticode 서명(Microsoft) + 파일 버전(= 미디어 빌드)이 메이저와 맞는지,
          Standard 는 미디어에 제품 키(PID)가 있는지. ISO 는 바꾸지 않는다.
  - 이름: mssql-<메이저>-<빌드>-<에디션>-x64.iso  (예: mssql-2022-16.0.1000.6-standard-x64.iso)
  - SHA256SUMS, LATEST(가장 높은 빌드)를 다시 만든다. 설치: install-mssql.ps1 (같은 폴더에 함께 올라감)
  - 올리기: bash auto/publish-s3.sh windows mssql<메이저>

.EXAMPLE
  .\packages\mssql\windows\fetch-mssql-media.ps1 -Major 2022 -Edition Standard  -File D:\iso\SW_DVD9_SQL_Svr_Standard_Edtn_2022_64Bit_Korean.ISO
  .\packages\mssql\windows\fetch-mssql-media.ps1 -Major 2019 -Edition Developer -File D:\iso\SQLServer2019-x64-KOR-Dev.iso
#>
param(
  [Parameter(Mandatory = $true)][ValidateSet('2019', '2022')][string]$Major,
  [Parameter(Mandatory = $true)][ValidateSet('Standard', 'Developer')][string]$Edition,
  [Parameter(Mandatory = $true)][string]$File,
  [string]$OutDir
)
$ErrorActionPreference = 'Stop'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')

$Repo = "mssql$Major"
if (-not $OutDir) { $OutDir = Join-Path $Root "dist\windows\$Repo" }
$Prefix = @{ '2019' = '15.0'; '2022' = '16.0' }[$Major]
$File = (Resolve-Path -LiteralPath $File).Path

# SQL Server 실행 파일의 버전 정보는 2022.0160.1000.06 형식 → 16.0.1000.6
function ConvertTo-SqlBuild([string]$v) {
  if (-not $v) { return '' }
  $p = ($v -replace '\s.*$', '').Split('.') | ForEach-Object { [int]$_ }
  if ($p.Count -lt 4) { return '' }
  if ($p[0] -ge 2000) { return '{0}.{1}.{2}.{3}' -f [math]::Floor($p[1] / 10), ($p[1] % 10), $p[2], $p[3] }
  return '{0}.{1}.{2}.{3}' -f $p[0], $p[1], $p[2], $p[3]
}

Write-Step "ISO: $File ($([math]::Round((Get-Item -LiteralPath $File).Length / 1MB)) MB)"
$mounted = $false
try {
  $img = Mount-DiskImage -ImagePath $File -Access ReadOnly -PassThru
  $mounted = $true
  $drive = $null
  for ($i = 0; $i -lt 30 -and -not $drive; $i++) { $drive = ($img | Get-Volume -ErrorAction SilentlyContinue).DriveLetter; if (-not $drive) { Start-Sleep -Milliseconds 500 } }   # 마운트 직후엔 드라이브 문자가 늦게 붙기도 함
  if (-not $drive) { throw 'ISO 를 마운트했지만 드라이브 문자가 붙지 않았습니다' }
  if (-not $drive) { throw 'ISO 를 마운트했지만 드라이브 문자가 없습니다' }
  $setup = "${drive}:\setup.exe"
  if (-not (Test-Path $setup)) { throw "ISO 에 setup.exe 가 없습니다 (SQL Server 설치 미디어가 아님)" }

  $sig = Get-AuthenticodeSignature -FilePath $setup
  if ($sig.Status -ne 'Valid') { throw "setup.exe 서명이 유효하지 않습니다 ($($sig.Status))" }
  if ($sig.SignerCertificate.Subject -notmatch '(^|, )O="?Microsoft Corporation"?(,|$)') { throw "setup.exe 서명자가 Microsoft 가 아닙니다: $($sig.SignerCertificate.Subject)" }
  Write-Ok "setup.exe 서명 유효: $($sig.SignerCertificate.GetNameInfo('SimpleName', $false))"

  $vi = (Get-Item $setup).VersionInfo
  $build = ConvertTo-SqlBuild $vi.ProductVersion
  if (-not $build) { $build = ConvertTo-SqlBuild $vi.FileVersion }
  if (-not $build.StartsWith("$Prefix.")) { throw "SQL Server $Major($Prefix.x) 미디어가 아닙니다: setup.exe 버전 $($vi.FileVersion)" }
  Write-Ok "미디어 빌드: $build"

  # 제품 키(PID): 값은 출력하지 않고 있는지만 본다
  $ini = "${drive}:\x64\DefaultSetup.ini"
  $hasPid = (Test-Path $ini) -and ((Get-Content $ini) -match '^\s*PID\s*=\s*"?[0-9A-Z]{5}(-[0-9A-Z]{5}){4}"?\s*$')
  if ($Edition -eq 'Standard') {
    if (-not $hasPid) { throw 'Standard 인데 미디어에 제품 키(x64\DefaultSetup.ini 의 PID)가 없습니다 — 볼륨 라이선스 ISO 인지 확인 (키 없는 미디어는 Evaluation 으로 설치됨)' }
    Write-Ok '제품 키 있음 (값은 출력하지 않음)'
  } else {
    Write-Ok "Developer 미디어 (제품 키 $(if ($hasPid) { '있음' } else { '없음' }))"
  }
} finally {
  if ($mounted) { Dismount-DiskImage -ImagePath $File | Out-Null }
}

# ---------- 저장 ----------
New-Item -ItemType Directory -Force $OutDir | Out-Null
$name = "mssql-$Major-$build-$($Edition.ToLower())-x64.iso"
$dest = Join-Path $OutDir $name
$hash = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLower()
if (Test-Path $dest) {
  if ((Get-FileHash $dest -Algorithm SHA256).Hash.ToLower() -ne $hash) { throw "같은 이름의 다른 파일이 이미 있습니다: $dest (확인 후 직접 지우고 다시 실행)" }
  Write-Ok '이미 있음 (같은 파일)'
} else {
  Copy-Item -LiteralPath $File "$dest.part"
  if ((Get-FileHash "$dest.part" -Algorithm SHA256).Hash.ToLower() -ne $hash) { Remove-Item "$dest.part"; throw '복사본의 SHA256 이 다릅니다' }
  Move-Item "$dest.part" $dest
  Write-Ok "저장: $dest"
}

# ---------- SHA256SUMS, LATEST (가장 높은 빌드) ----------
$re = "^mssql-$Major-(\d+\.\d+\.\d+\.\d+)-(standard|developer)-x64\.iso$"
$files = @(Get-ChildItem $OutDir -Filter '*.iso' | Where-Object { $_.Name -match $re } |
  Sort-Object { [version]([regex]::Match($_.Name, $re).Groups[1].Value) }, Name)
$lines = $files | ForEach-Object { "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.Name }
[IO.File]::WriteAllText((Join-Path $OutDir 'SHA256SUMS'), (($lines -join "`n") + "`n"))
$latest = [regex]::Match($files[-1].Name, $re).Groups[1].Value
[IO.File]::WriteAllText((Join-Path $OutDir 'LATEST'), "$latest`n")
Write-Step "SHA256SUMS ($($files.Count) 개), LATEST = $latest"
$lines | ForEach-Object { Write-Host "    $_" }
Write-Host ''
Write-Host "다음: 빌드 서버에서  bash auto/publish-s3.sh windows $Repo   ($OutDir 를 dist/windows/$Repo 로 복사)"
