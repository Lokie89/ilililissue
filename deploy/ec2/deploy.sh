#!/usr/bin/env bash
# 로컬 PC에서 EC2 한 대(Docker 없이)로 배포한다. 저장소 어디서 실행해도 된다. 자세한 절차는 deploy/ec2/README.md.
#   deploy/ec2/deploy.sh setup <ssh 대상> <도메인>   처음 한 번: 서버에 Java·MySQL·Node·Caddy·Codex 설치
#   deploy/ec2/deploy.sh <ssh 대상>                  로컬에서 빌드한 뒤 배포
#   deploy/ec2/deploy.sh rollback <ssh 대상>         직전 릴리스로 되돌리기(DB 마이그레이션은 되돌리지 않는다)
# <ssh 대상> 예: ubuntu@13.125.0.10. 키는 SSH_KEY=~/.ssh/key.pem 이나 ~/.ssh/config로 준다.
# SKIP_TESTS=1 이면 백엔드 테스트를 건너뛴다.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/deploy/ec2"
REMOTE_DIR=/tmp/ilililissue-deploy
SSH_OPTS=(-o StrictHostKeyChecking=accept-new)
if [ -n "${SSH_KEY:-}" ]; then
  SSH_OPTS+=(-i "$SSH_KEY")
fi

usage() {
  sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

# 서버 쪽 스크립트와 설정 파일을 올린다. 매번 올려서 저장소의 최신 내용을 쓴다.
upload_scripts() {
  ssh "${SSH_OPTS[@]}" "$1" "rm -rf $REMOTE_DIR && mkdir -p $REMOTE_DIR"
  scp "${SSH_OPTS[@]}" -q "$HERE"/*.sh "$HERE"/*.service "$HERE"/Caddyfile "$HERE"/mysql.cnf "$1:$REMOTE_DIR/"
}

# 서버에서는 빌드하지 않는다(메모리가 튄다). jar와 Next.js standalone 결과물만 묶어 RELEASE_TGZ에 둔다.
build() {
  cd "$ROOT"
  if [ "${SKIP_TESTS:-}" = 1 ]; then
    ./gradlew --no-daemon bootJar -x test
  else
    ./gradlew --no-daemon test bootJar
  fi
  (cd web && npm ci && BACKEND_URL=http://127.0.0.1:8080 NEXT_TELEMETRY_DISABLED=1 npm run build)

  local out jar
  out="$(mktemp -d)"
  jar="$(ls build/libs/*.jar | grep -v -- '-plain\.jar$' | head -1)"
  mkdir -p "$out/web"
  cp "$jar" "$out/app.jar"
  cp -R web/.next/standalone/. "$out/web/"
  cp -R web/.next/static "$out/web/.next/static"
  if [ -d web/public ]; then
    cp -R web/public "$out/web/public"
  fi
  RELEASE_TGZ="$out.tgz"
  COPYFILE_DISABLE=1 tar --no-xattrs -czf "$RELEASE_TGZ" -C "$out" .
  rm -rf "$out"
}

case "${1:-}" in
  setup)
    [ $# -eq 3 ] || usage
    [[ "$3" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "도메인 형식이 아닙니다: $3"; exit 1; }
    upload_scripts "$2"
    ssh -t "${SSH_OPTS[@]}" "$2" "sudo bash $REMOTE_DIR/setup.sh $3"
    ;;
  rollback)
    [ $# -eq 2 ] || usage
    upload_scripts "$2"
    ssh "${SSH_OPTS[@]}" "$2" "sudo bash $REMOTE_DIR/activate.sh --rollback"
    ;;
  '' | -h | --help)
    usage
    ;;
  *)
    [ $# -eq 1 ] || usage
    build
    upload_scripts "$1"
    scp "${SSH_OPTS[@]}" -q "$RELEASE_TGZ" "$1:/tmp/ilililissue-release.tgz"
    rm -f "$RELEASE_TGZ"
    ssh "${SSH_OPTS[@]}" "$1" "sudo bash $REMOTE_DIR/activate.sh /tmp/ilililissue-release.tgz"
    ;;
esac
