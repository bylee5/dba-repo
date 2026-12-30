<#
.SYNOPSIS
  AWS CLI v2 / Amazon CloudWatch Agent 의 Windows 공식 MSI 를 받아 검증하고 사내 저장소 디렉터리에 넣는다.

.DESCRIPTION
  - aws-cli2          : https://awscli.amazonaws.com/AWSCLIV2-<버전>.msi
                        버전을 지정하지 않으면 GitHub 태그(aws/aws-cli) 중 MSI 가 올라온 최신 2개.
  - cloudwatch-agent1 : https://amazoncloudwatch-agent.s3.amazonaws.com/windows/amd64/<공식 버전>/amazon-cloudwatch-agent.msi
                        공개된 버전이 최신 하나뿐(info/latest/CWAGENT_VERSION)이라 최신만 받는다.
                        버전 표기는 Linux RPM 과 같게: 공식 1.300075.0b2061 → 1.300075.0.2061
  - 검증: Authenticode 서명이 유효하고 서명자가 Amazon Web Services, Inc. 인지, MSI 제품 이름이 맞는지.
          aws-cli 는 MSI ProductVersion(2.44.10.0)도 버전과 비교한다.
          CloudWatch MSI 의 ProductVersion(1.4.x)은 에이전트 버전과 다른 번호라 비교하지 않는다
          (버전은 내려받은 경로로 정해지고, 설치 스크립트가 설치 뒤 에이전트 버전을 확인).
  - MSI 파일은 바꾸지 않는다 (서명 유지). 이름만 사내 규칙(RPM 패키지 이름)으로 정리:
      AWSCLIV2-2.44.10.msi                          → aws-cli-v2-2.44.10-x86_64.msi
      1.300075.0b2061/amazon-cloudwatch-agent.msi   → amazon-cloudwatch-agent-1.300075.0.2061-x86_64.msi
  - SHA256SUMS, LATEST 를 다시 만든다 (설치 스크립트가 이 값으로 검증). 공용 함수: windows/msi-lib.ps1

  결과 (S3 의 windows/<저장소> 에 그대로 올림: auto/publish-s3.sh windows <저장소>):
    dist/windows/aws-cli2/           aws-cli-v2-<버전>-x86_64.msi, SHA256SUMS, LATEST
    dist/windows/cloudwatch-agent1/  amazon-cloudwatch-agent-<버전>-x86_64.msi, SHA256SUMS, LATEST

.EXAMPLE
  .\packages\aws\windows\fetch-windows.ps1                       # 두 저장소 모두
  .\packages\aws\windows\fetch-windows.ps1 aws-cli2 2.44.10      # 버전 지정
  .\packages\aws\windows\fetch-windows.ps1 cloudwatch-agent1
#>
param(
  [ValidateSet('all', 'aws-cli2', 'cloudwatch-agent1')][string]$Repo = 'all',
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Versions
)
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $Root 'windows\msi-lib.ps1')
$ProgressPreference = 'SilentlyContinue'
$SignerRe = '(^|, )O="?Amazon Web Services, Inc\.?"?(,|$)'
$CwBase = 'https://amazoncloudwatch-agent.s3.amazonaws.com'

$Repos = [ordered]@{
  'aws-cli2' = @{
    Prefix = 'aws-cli-v2-'; Suffix = '-x86_64.msi'; ProductRe = '^AWS Command Line Interface v2$'; CheckVersion = $true
    Url    = { param($v) "https://awscli.amazonaws.com/AWSCLIV2-$v.msi" }
  }
  'cloudwatch-agent1' = @{
    Prefix = 'amazon-cloudwatch-agent-'; Suffix = '-x86_64.msi'; ProductRe = '^Amazon CloudWatch Agent$'; CheckVersion = $false
    # RPM 식 버전 1.300075.0.2061 → 공식 경로 1.300075.0b2061
    Url    = { param($v) "$CwBase/windows/amd64/$($v -replace '\.(\d+)$', 'b$1')/amazon-cloudwatch-agent.msi" }
  }
}

function Get-AwsCliVersions {
  # GitHub 태그 2.X.Y (높은 → 낮은 10개). 비인증 API 호출 한 번
  $tags = Invoke-RestMethod 'https://api.github.com/repos/aws/aws-cli/tags?per_page=100' -UseBasicParsing -Headers @{ 'User-Agent' = 'rpmbuilder' }
  @($tags | ForEach-Object name | Where-Object { $_ -match '^2\.\d+\.\d+$' } | Sort-Object -Descending { [version]$_ } | Select-Object -First 10)
}
function Get-CwLatest {
  $c = (Invoke-WebRequest "$CwBase/info/latest/CWAGENT_VERSION" -UseBasicParsing).Content
  if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
  $c = $c.Trim()
  if ($c -notmatch '^1\.\d+\.\d+b\d+$') { throw "CWAGENT_VERSION 형식이 다릅니다: $c" }
  $c -replace 'b(\d+)$', '.$1'
}

function Save-AwsMsi($cfg, $v, $out) {
  $dest = Join-Path $out "$($cfg.Prefix)$v$($cfg.Suffix)"
  $tmp = "$dest.part"
  $url = & $cfg.Url $v
  Write-Step (Split-Path $dest -Leaf)
  Write-Host "    다운로드: $url"
  Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
  try {
    $sig = Get-AuthenticodeSignature -FilePath $tmp
    if ($sig.Status -ne 'Valid') { throw "서명이 유효하지 않습니다 ($($sig.Status)): $url" }
    if ($sig.SignerCertificate.Subject -notmatch $SignerRe) { throw "서명자가 다릅니다: $($sig.SignerCertificate.Subject)" }
    Write-Ok "서명 유효: $($sig.SignerCertificate.GetNameInfo('SimpleName', $false)) (만료 $($sig.SignerCertificate.NotAfter.ToString('yyyy-MM-dd')))"
    $prod = Get-MsiProperty $tmp 'ProductName'; $pver = Get-MsiProperty $tmp 'ProductVersion'
    if ($prod -notmatch $cfg.ProductRe) { throw "MSI 제품 이름이 다릅니다: $prod" }
    if ($cfg.CheckVersion -and $pver -ne $v -and $pver -notlike "$v.*") { throw "MSI 버전이 다릅니다: $pver (기대: $v)" }
    Write-Ok "MSI 제품: $prod $pver"
    $hash = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
    if (Test-Path $dest) {
      if ((Get-FileHash $dest -Algorithm SHA256).Hash.ToLower() -ne $hash) { throw "같은 이름의 다른 파일이 이미 있습니다: $dest (확인 후 직접 지우고 다시 실행)" }
      Write-Ok '이미 있음 (같은 파일)'
    } else {
      Move-Item $tmp $dest
      Write-Ok "저장: $dest ($([math]::Round((Get-Item $dest).Length / 1MB)) MB)"
    }
  } finally {
    Remove-Item $tmp -ErrorAction SilentlyContinue
  }
}

$targets = if ($Repo -eq 'all') { @($Repos.Keys) } else { @($Repo) }
$want0 = @($Versions | Where-Object { $_ })
if ($want0.Count -and $targets.Count -gt 1) { throw '버전을 지정할 때는 저장소도 지정하세요 (aws-cli2 또는 cloudwatch-agent1).' }

foreach ($r in $targets) {
  $cfg = $Repos[$r]
  $out = Join-Path $Root "dist\windows\$r"
  New-Item -ItemType Directory -Force $out | Out-Null
  Write-Step "[$r] 받을 버전 확인"
  $want = $want0
  if ($want.Count -eq 0) {
    if ($r -eq 'cloudwatch-agent1') {
      $want = @(Get-CwLatest)
    } else {
      foreach ($v in (Get-AwsCliVersions)) {
        if (Test-Url (& $cfg.Url $v)) { $want = @($v) + $want } else { Write-Host "    $v : MSI 없음 (건너뜀)" }
        if ($want.Count -eq 2) { break }
      }
    }
    if ($want.Count -eq 0) { throw "[$r] 받을 수 있는 버전이 없습니다." }
    Write-Ok "자동 선택: $($want -join ', ')"
  }
  foreach ($v in $want) { Save-AwsMsi $cfg $v $out }
  Update-RepoIndex -Dir $out -Prefix $cfg.Prefix -Suffix $cfg.Suffix
}
