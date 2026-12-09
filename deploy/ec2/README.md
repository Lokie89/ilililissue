# 배포 (EC2 한 대, Docker 없이)

AWS EC2 한 대에 MySQL·API·웹·Caddy를 직접 설치하고 systemd로 띄웁니다. 빌드는 로컬 PC에서 하고 결과물만 올리므로 서버에서는 빌드 때문에 메모리가 튀지 않습니다.

```
인터넷 ─▶ Caddy (80/443, HTTPS 자동 발급)
            ├─ /api/*  ─▶ ilililissue-api (Spring Boot, 127.0.0.1:8080) ─▶ MySQL (127.0.0.1:3306)
            └─ 그 외   ─▶ ilililissue-web (Next.js, 127.0.0.1:3000) ── 서버 렌더링 시 API 직접 호출
                                    매일 07:00 뉴스 초안 ─▶ codex (이 서버의 ChatGPT 로그인)
```

## 서버 준비

- 인스턴스: **t4g.small(2GB, ARM)** 권장. t3.small(x86)도 됩니다. 시험 환경에서 상시 메모리는 약 660MB(MySQL 157MB, API 371MB, 웹 96MB, Caddy 36MB)였고, 07:00 Codex 실행 때 잠깐 늘어납니다. setup이 스왑 2GB를 만듭니다.
- OS: Ubuntu 24.04 LTS. 디스크 20GB 정도.
- 보안 그룹: 22(SSH, 내 IP만), 80, 443만 엽니다. 3306·8080·3000은 열지 않습니다(모두 127.0.0.1에서만 받습니다).
- 탄력적 IP를 붙이고, 도메인 DNS A 레코드를 그 IP로 지정합니다. 그래야 Caddy가 Let's Encrypt 인증서를 받습니다.
- 로컬 PC: JDK 17, Node.js 20 이상, `ssh`/`scp`.

## 처음 배포

```sh
# 1. 서버 설치(한 번). Java 17, MySQL 8, Node.js 22, Caddy, Codex CLI, 스왑, 백업 cron, .env 생성
SSH_KEY=~/.ssh/ilililissue.pem deploy/ec2/deploy.sh setup ubuntu@<서버 IP> <도메인>

# 2. Codex 로그인(한 번). 서버에 접속해서 실행하고, 화면의 주소·코드로 브라우저에서 본인 ChatGPT 계정으로 로그인
ssh -i ~/.ssh/ilililissue.pem ubuntu@<서버 IP>
sudo -iu ilililissue codex login --device-auth
sudo -iu ilililissue codex exec --skip-git-repo-check --ephemeral --sandbox read-only "ok라고만 답해"   # 확인
exit

# 3. 빌드하고 배포
SSH_KEY=~/.ssh/ilililissue.pem deploy/ec2/deploy.sh ubuntu@<서버 IP>
```

- `--device-auth`가 막혀 있으면 ChatGPT 설정의 보안 항목에서 Codex 기기 코드 로그인을 허용하거나, 로컬 PC의 `~/.codex/auth.json`을 서버의 `/srv/ilililissue/.codex/auth.json`(소유자 `ilililissue`, 권한 600)으로 복사합니다.
- 비밀값(DB 비밀번호, `JWT_SECRET`)은 setup이 만들어 `/srv/ilililissue/.env`(root만 읽기)에 둡니다. 바꾸려면 `sudo nano /srv/ilililissue/.env` 후 `sudo systemctl restart ilililissue-api`.
- DB 스키마는 API가 시작할 때 Flyway가 만듭니다.

### 관리자 지정

웹에서 가입한 뒤 서버에서 역할을 바꿉니다. 다시 로그인하면 적용됩니다.

```sh
sudo mysql ilililissue -e "UPDATE member SET role = 'ADMIN' WHERE email = '<이메일>'"
```

## 업데이트와 되돌리기

```sh
deploy/ec2/deploy.sh ubuntu@<서버 IP>            # 테스트 → 빌드 → 업로드 → DB 백업 → 교체 → 상태 확인
SKIP_TESTS=1 deploy/ec2/deploy.sh ubuntu@<서버 IP>
deploy/ec2/deploy.sh rollback ubuntu@<서버 IP>   # 직전 릴리스로
```

- 릴리스는 `/srv/ilililissue/releases/<시각>`에 풀고 `current` 링크를 바꿉니다. 최근 3개만 남깁니다.
- 교체 뒤 3분 안에 API(`/api/categories`)와 웹이 응답하지 않으면 직전 릴리스로 자동으로 되돌립니다.
- 되돌리기는 코드만 되돌립니다. 새 마이그레이션이 이미 적용됐다면 배포 직전 백업으로 DB를 복구해야 할 수 있습니다.

## 운영

| 할 일 | 명령 |
|---|---|
| 상태 | `systemctl status ilililissue-api ilililissue-web mysql caddy` |
| 로그 | `journalctl -u ilililissue-api -f` (웹은 `ilililissue-web`) |
| 재시작 | `sudo systemctl restart ilililissue-api` |
| 메모리 | `free -m`, `systemctl status ilililissue-api` 의 Memory |
| Codex 로그인 상태 | `sudo -iu ilililissue codex login status` |

- 뉴스 초안: `.env`의 `NEWS_DRAFT_ENABLED=true`, `NEWS_DRAFT_WRITER=codex-cli`면 매일 07:00에 만듭니다. 실패하면 API 로그에 `뉴스 초안 자동 실행 실패`가 남습니다. 로그인이 풀렸으면 2번 로그인을 다시 합니다.
- 서버 파일 위치: 앱 `/srv/ilililissue/current`, 이미지 `/srv/ilililissue/data/issue-images`, Codex 로그인 `/srv/ilililissue/.codex`, 백업 `/srv/ilililissue/backups`.

## 백업

- 매일 04:00과 배포 직전에 `/srv/ilililissue/backups/`에 gzip 덤프를 남기고 14일 지난 파일을 지웁니다(`/etc/cron.d/ilililissue`).
- 서버가 사라지면 백업도 사라지므로 S3 등 서버 밖에도 복사해 두는 것을 권장합니다. 이슈 이미지(`data/issue-images`)도 같이 보관합니다.

복구:

```sh
gunzip -c /srv/ilililissue/backups/<파일>.sql.gz | sudo mysql ilililissue
```

## 파일

| 파일 | 위치(서버) | 설명 |
|---|---|---|
| `deploy.sh` | 로컬 | setup·배포·되돌리기 진입점 |
| `setup.sh` | 한 번 실행 | 패키지 설치, 사용자·폴더, `.env`, DB, Caddy, 서비스 등록 |
| `activate.sh` | 배포마다 실행 | 백업, 릴리스 교체, 상태 확인, 자동 되돌리기 |
| `backup.sh` | `/srv/ilililissue/bin/` | MySQL 덤프 |
| `ilililissue-api.service`, `ilililissue-web.service` | `/etc/systemd/system/` | JVM 힙 384MB, Node 힙 192MB |
| `mysql.cnf` | `/etc/mysql/mysql.conf.d/zz-ilililissue.cnf` | 버퍼 풀 128MB, performance_schema 끔, 127.0.0.1만 |
| `Caddyfile` | `/etc/caddy/Caddyfile` | HTTPS, `/api/*` 분기 |
