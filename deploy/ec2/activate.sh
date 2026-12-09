#!/usr/bin/env bash
# 서버에서 root로 실행한다. deploy.sh가 부른다.
#   activate.sh <릴리스.tgz>   DB 백업 → 새 릴리스로 바꾸고 재시작 → 상태 확인(실패하면 직전 릴리스로 되돌림)
#   activate.sh --rollback     직전 릴리스로 되돌린다
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP_USER=ilililissue
APP_HOME=/srv/ilililissue
KEEP_RELEASES=3

[ "$(id -u)" -eq 0 ] || { echo "root로 실행하세요(sudo)"; exit 1; }
[ $# -eq 1 ] || { echo "사용법: activate.sh <릴리스.tgz> | --rollback"; exit 1; }

releases() {
  find "$APP_HOME/releases" -mindepth 1 -maxdepth 1 -type d | sort
}

# 저장소의 서비스 파일·백업 스크립트가 바뀌었을 수 있어 매번 설치한다.
install_files() {
  install -m 644 "$HERE/ilililissue-api.service" "$HERE/ilililissue-web.service" /etc/systemd/system/
  install -m 755 "$HERE/backup.sh" "$APP_HOME/bin/backup.sh"
  systemctl daemon-reload
}

switch_to() {
  ln -sfn "$1" "$APP_HOME/current.tmp"
  mv -Tf "$APP_HOME/current.tmp" "$APP_HOME/current"
  systemctl restart ilililissue-api ilililissue-web
  echo "현재 릴리스: $(basename "$1")"
}

# API는 Flyway 마이그레이션까지 끝나야 응답한다. 최대 3분 기다린다.
healthy() {
  local i
  for i in $(seq 1 90); do
    if curl -fs -o /dev/null http://127.0.0.1:8080/api/categories \
      && curl -fs -o /dev/null http://127.0.0.1:3000/; then
      return 0
    fi
    sleep 2
  done
  return 1
}

check_or_restore() {
  if healthy; then
    echo "상태 확인 통과"
    return
  fi
  echo "상태 확인 실패. 로그: journalctl -u ilililissue-api -n 200 / journalctl -u ilililissue-web -n 200"
  if [ -n "$1" ]; then
    echo "직전 릴리스로 되돌립니다(DB 마이그레이션은 되돌리지 않습니다)."
    switch_to "$1"
  fi
  exit 1
}

install_files
current="$(readlink -f "$APP_HOME/current" 2>/dev/null || true)"

if [ "$1" = --rollback ]; then
  [ -n "$current" ] || { echo "배포된 릴리스가 없습니다."; exit 1; }
  previous="$(releases | awk -v c="$current" '$0 < c' | tail -1)"
  [ -n "$previous" ] || { echo "되돌릴 이전 릴리스가 없습니다."; exit 1; }
  switch_to "$previous"
  check_or_restore ""
  exit 0
fi

archive="$1"
[ -f "$archive" ] || { echo "릴리스 파일이 없습니다: $archive"; exit 1; }

"$APP_HOME/bin/backup.sh"

release="$APP_HOME/releases/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$release"
tar -xzf "$archive" -C "$release" --no-same-owner
chown -R "$APP_USER:$APP_USER" "$release"
rm -f "$archive"

switch_to "$release"
check_or_restore "$current"

releases | head -n -"$KEEP_RELEASES" | xargs -r rm -rf
