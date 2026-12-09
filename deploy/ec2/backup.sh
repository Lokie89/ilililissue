#!/usr/bin/env bash
# MySQL 백업(root). cron(/etc/cron.d/ilililissue)이 매일 04:00에, activate.sh가 배포 직전에 실행한다.
# 14일이 지난 백업은 지운다. 서버 밖(S3 등)에도 복사해 두는 것을 권장한다.
set -euo pipefail

dir=/srv/ilililissue/backups
file="$dir/ilililissue-$(date +%Y%m%d-%H%M%S).sql.gz"
mkdir -p "$dir"
if ! mysqldump --single-transaction --routines ilililissue | gzip > "$file"; then
  rm -f "$file"
  echo "backup 실패" >&2
  exit 1
fi
find "$dir" -name 'ilililissue-*.sql.gz' -mtime +14 -delete
echo "backup: $file"
