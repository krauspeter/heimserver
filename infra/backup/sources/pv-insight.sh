# pv-insight: the TimescaleDB with the measurements, which cannot be collected again.
# The settings come from .env.pv-insight. The extra steps for TimescaleDB are explained in the repo
# pv-insight, docs/backup.md.
# shellcheck shell=bash

# Empty database in a throwaway container, started by infra/ops/backup.sh for the restore test.
PV_TEST_URL=${PV_TEST_URL:-postgresql://pv_insight:restore-test@pv-insight-restore-test/pv_insight}

pv_sql() { PGCONNECT_TIMEOUT=10 psql -X -q -v ON_ERROR_STOP=1 -At -d "$1" -c "$2"; }

collect_pv-insight() {  # collect_pv-insight <target folder>
  [ -n "${DATABASE_URL:-}" ] || { log "  DATABASE_URL is missing in .env.pv-insight"; return 1; }
  # Counted before the dump: the logger keeps running, so the dump can have a few rows more.
  pv_sql "$DATABASE_URL" 'SELECT count(*) FROM measurements' >"$1/rows"
  pv_sql "$DATABASE_URL" "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb'" \
    >"$1/timescaledb-version"
  # It warns about circular foreign keys in TimescaleDB's own tables; that is harmless.
  PGCONNECT_TIMEOUT=10 pg_dump -Fc -f "$1/pv_insight.dump" -d "$DATABASE_URL"
}

verify_pv-insight() {  # verify_pv-insight <unpacked folder>
  local content
  content=$(pg_restore --list "$1/pv_insight.dump")
  grep -q ' TABLE public measurements ' <<<"$content" ||
    { log "  the table measurements is missing in the dump"; return 1; }
  [ "$(cat "$1/rows")" -gt 0 ] || { log "  the table measurements is empty"; return 1; }
}

restore_pv-insight() {  # restore_pv-insight <unpacked folder>: only for the restore test
  local want got
  pv_sql "$PV_TEST_URL" 'CREATE EXTENSION IF NOT EXISTS timescaledb'
  want=$(cat "$1/timescaledb-version")
  got=$(pv_sql "$PV_TEST_URL" "SELECT extversion FROM pg_extension WHERE extname = 'timescaledb'")
  # Happens once after an update, until the next nightly backup.
  [ "$want" = "$got" ] || { log "  the dump is from TimescaleDB $want, not $got"; return 1; }
  pv_sql "$PV_TEST_URL" 'SELECT timescaledb_pre_restore()' >/dev/null
  pg_restore --no-owner --exit-on-error -d "$PV_TEST_URL" "$1/pv_insight.dump"
  pv_sql "$PV_TEST_URL" 'SELECT timescaledb_post_restore()' >/dev/null
  want=$(cat "$1/rows")
  got=$(pv_sql "$PV_TEST_URL" 'SELECT count(*) FROM measurements')
  [ "$got" -ge "$want" ] || { log "  restored $got rows instead of at least $want"; return 1; }
  log "  restored $got rows"
}
