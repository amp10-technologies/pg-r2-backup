#!/bin/bash
set -euo pipefail

# One-shot mode: `docker run ... backup.sh` or `restore.sh ...`
if [ "$#" -gt 0 ]; then
  exec "$@"
fi

: "${BACKUP_CRON:?}"

# BACKUP_CRON must be "MINUTE HOUR * * *" (daily at HH:MM in $TZ).
# Previous implementation used dcron, which fails with
# "setpgid: Operation not permitted" under common Docker security
# contexts (no-new-privileges, locked-down seccomp). For schedules
# more complex than once-daily, drive backup.sh from host cron instead.
if ! [[ "$BACKUP_CRON" =~ ^([0-9]+)[[:space:]]+([0-9]+)[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*$ ]]; then
  echo "[entrypoint] ERROR: BACKUP_CRON must be 'MINUTE HOUR * * *' (got: '$BACKUP_CRON')" >&2
  echo "[entrypoint] For richer schedules, run /app/scripts/backup.sh from host cron." >&2
  exit 1
fi
CRON_MINUTE="${BASH_REMATCH[1]}"
CRON_HOUR="${BASH_REMATCH[2]}"

if (( 10#$CRON_MINUTE > 59 || 10#$CRON_HOUR > 23 )); then
  echo "[entrypoint] ERROR: BACKUP_CRON out of range (got: '$BACKUP_CRON')" >&2
  exit 1
fi

echo "[entrypoint] schedule: $(printf '%02d:%02d' "$CRON_HOUR" "$CRON_MINUTE") ${TZ:-UTC} daily"

SLEEP_PID=
trap 'echo "[entrypoint] terminating"; [ -n "$SLEEP_PID" ] && kill "$SLEEP_PID" 2>/dev/null || true; exit 0' TERM INT

seconds_until_next() {
  local now_h now_m now_s now_secs target_secs delta
  IFS=: read -r now_h now_m now_s < <(date +%H:%M:%S)
  now_secs=$((10#$now_h * 3600 + 10#$now_m * 60 + 10#$now_s))
  target_secs=$((10#$CRON_HOUR * 3600 + 10#$CRON_MINUTE * 60))
  delta=$((target_secs - now_secs))
  (( delta <= 0 )) && delta=$((delta + 86400))
  printf '%d' "$delta"
}

while true; do
  delta=$(seconds_until_next)
  echo "[entrypoint] next backup in ${delta}s"
  sleep "$delta" &
  SLEEP_PID=$!
  wait "$SLEEP_PID" || true
  SLEEP_PID=
  /app/scripts/backup.sh || echo "[entrypoint] backup script exited non-zero" >&2
done
