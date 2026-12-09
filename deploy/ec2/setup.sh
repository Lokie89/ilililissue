#!/usr/bin/env bash
# EC2(Ubuntu 24.04) 처음 설치. deploy.sh setup이 올린 뒤 root로 실행한다. 다시 실행해도 된다(.env와 DB 비밀번호는 유지).
#   sudo bash setup.sh <도메인>
set -euo pipefail

DOMAIN="${1:?도메인을 주세요}"
HERE="$(cd "$(dirname "$0")" && pwd)"
APP_USER=ilililissue
APP_HOME=/srv/ilililissue
ENV_FILE="$APP_HOME/.env"
NODE_MAJOR=22
CODEX_VERSION=0.174.0

[ "$(id -u)" -eq 0 ] || { echo "root로 실행하세요(sudo)"; exit 1; }

echo "== 시간대, 스왑"
timedatectl set-timezone Asia/Seoul
if ! swapon --show | grep -q .; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
echo 'vm.swappiness=10' > /etc/sysctl.d/99-ilililissue.conf
sysctl -q -p /etc/sysctl.d/99-ilililissue.conf

echo "== 패키지(Java 17, MySQL 8, Caddy)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends openjdk-17-jre-headless mysql-server caddy curl ca-certificates xz-utils openssl

echo "== Node.js $NODE_MAJOR, Codex CLI $CODEX_VERSION"
if ! node --version 2>/dev/null | grep -q "^v$NODE_MAJOR\."; then
  case "$(uname -m)" in
    aarch64) arch=arm64 ;;
    x86_64) arch=x64 ;;
    *) echo "지원하지 않는 CPU: $(uname -m)"; exit 1 ;;
  esac
  base="https://nodejs.org/dist/latest-v$NODE_MAJOR.x"
  sums="$(curl -fsSL "$base/SHASUMS256.txt")"
  file="$(echo "$sums" | awk -v suffix="linux-$arch.tar.xz" '$2 ~ suffix"$" {print $2}')"
  curl -fsSL "$base/$file" -o "/tmp/$file"
  (cd /tmp && echo "$sums" | grep " $file\$" | sha256sum -c -)
  tar -xJf "/tmp/$file" -C /usr/local --strip-components=1
  rm -f "/tmp/$file"
fi
npm install -g --no-fund --no-audit "@openai/codex@$CODEX_VERSION"

echo "== 앱 사용자, 폴더"
id "$APP_USER" >/dev/null 2>&1 || useradd --system --create-home --home-dir "$APP_HOME" --shell /bin/bash "$APP_USER"
install -d -o "$APP_USER" -g "$APP_USER" -m 750 "$APP_HOME" "$APP_HOME/data" "$APP_HOME/data/issue-images" "$APP_HOME/releases"
install -d -m 755 "$APP_HOME/bin"
install -d -m 700 "$APP_HOME/backups"
install -m 755 "$HERE/backup.sh" "$APP_HOME/bin/backup.sh"

echo "== 환경변수($ENV_FILE)"
if [ ! -f "$ENV_FILE" ]; then
  # systemd(root)가 읽어 서비스에 넘기므로 root만 읽을 수 있게 둔다.
  install -m 600 /dev/null "$ENV_FILE"
  cat > "$ENV_FILE" <<EOF
SPRING_PROFILES_ACTIVE=prod
DB_URL=jdbc:mysql://127.0.0.1:3306/ilililissue
DB_USERNAME=ilililissue
DB_PASSWORD=$(openssl rand -hex 24)
JWT_SECRET=$(openssl rand -base64 48 | tr -d '\n')
ALLOWED_ORIGINS=https://$DOMAIN
ISSUE_IMAGE_DIR=$APP_HOME/data/issue-images
# 뉴스 자동 초안: 매일 07:00. codex-cli는 이 서버에 로그인한 ChatGPT 계정을 쓴다(키 불필요).
NEWS_DRAFT_ENABLED=true
NEWS_DRAFT_WRITER=codex-cli
NEWS_DRAFT_CODEX_MODEL=
OPENAI_API_KEY=
# 메모리 2GB 서버 기준. 힙을 늘리면 MySQL·웹과 메모리를 나눠 쓴다는 점을 고려한다.
JAVA_OPTS=-Xms128m -Xmx384m -XX:MaxMetaspaceSize=192m -XX:ReservedCodeCacheSize=64m -XX:+UseSerialGC -Xss512k
EOF
  echo "새로 만들었습니다. 값은 sudo cat $ENV_FILE 로 확인합니다."
fi

echo "== MySQL"
install -m 644 "$HERE/mysql.cnf" /etc/mysql/mysql.conf.d/zz-ilililissue.cnf
systemctl restart mysql
db_password="$(grep '^DB_PASSWORD=' "$ENV_FILE" | cut -d= -f2-)"
mysql <<SQL
CREATE DATABASE IF NOT EXISTS ilililissue CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
CREATE USER IF NOT EXISTS 'ilililissue'@'localhost' IDENTIFIED BY '$db_password';
CREATE USER IF NOT EXISTS 'ilililissue'@'127.0.0.1' IDENTIFIED BY '$db_password';
GRANT ALL PRIVILEGES ON ilililissue.* TO 'ilililissue'@'localhost', 'ilililissue'@'127.0.0.1';
SQL

echo "== Caddy(HTTPS)"
sed "s/__DOMAIN__/$DOMAIN/g" "$HERE/Caddyfile" > /etc/caddy/Caddyfile
caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
systemctl enable caddy
systemctl reload-or-restart caddy

echo "== 서비스, 백업 cron"
install -m 644 "$HERE/ilililissue-api.service" "$HERE/ilililissue-web.service" /etc/systemd/system/
systemctl daemon-reload
# 첫 배포(deploy.sh <ssh 대상>) 때 시작한다.
systemctl enable ilililissue-api ilililissue-web
echo "0 4 * * * root $APP_HOME/bin/backup.sh >> $APP_HOME/backups/backup.log 2>&1" > /etc/cron.d/ilililissue

cat <<EOF

설치를 마쳤습니다. 다음 순서로 진행합니다.
1. Codex 로그인(ChatGPT 계정, 한 번만):
     sudo -iu $APP_USER codex login --device-auth
   화면의 주소와 코드로 브라우저에서 로그인합니다.
2. 로그인 확인:
     sudo -iu $APP_USER codex exec --skip-git-repo-check --ephemeral --sandbox read-only "ok라고만 답해"
3. 로컬 PC에서 첫 배포:
     deploy/ec2/deploy.sh <ssh 대상>
EOF
