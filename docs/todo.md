# dba-repo 남은 일

> 기준일: 2026-12-30

| 항목 | 담당 | 상태 |
| --- | --- | --- |
| 빌드 서버에서 첫 업로드(bootstrap), dba-release 배포, IAM `status/*` 권한 | 서버 작업 | 보류 중 |
| Slack 웹훅 등록 (알림 채널의 Incoming Webhook) → `bash auto/notify-test.sh` 로 확인 | 서버 작업 |  |
| Slack 앱 dba-repo 만들기 (`auto/slack-app-manifest.yaml`) → 토큰 2개 등록 → `dba-repo-slack` 서비스 시작 (알림 버튼용) | 서버 작업 |  |
| 새 저장소 첫 업로드: xtrabackup84, xtrabackup97, pt-binlog-backfill0, cloudwatch-agent1, aws-cli2, alinux4 의 aliyun-cli3·ossutil2 (`bootstrap` → `release`), Windows aws-cli2·cloudwatch-agent1·aliyun-cli3·ossutil2 (`publish-s3.sh windows`) | 서버 작업 | 보류 중 |
| SQL Server 배포물 업로드: mssql2019 (Developer), mssql2019-patch, mssql2022-patch (`publish-s3.sh windows`) | 서버 작업 | 파일 준비됨 |
| SQL Server 설치 ISO: 2022 Developer (구독 계정), 2019·2022 Standard (볼륨 라이선스 센터) | ISO 제공 필요 |  |
| SQL Server 첫 실제 설치 (Windows Server EC2) 로 install-mssql.ps1 확인 | 시험 필요 |  |
| Windows 클라우드 도구 첫 실제 설치로 install-aws-msi.ps1 · install-alibaba-cli.ps1 확인 | 시험 필요 |  |
| 서버의 S3 접근 방식 (S3 게이트웨이 엔드포인트) · 버킷 공개 범위 | 결정 필요 |  |
| 알리바바: OSS 버킷·RAM 키 준비, 첫 업로드 | 준비 필요 |  |
| 현황 페이지에 alinux4 표시 | 미정 |  |
