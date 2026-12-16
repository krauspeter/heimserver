#!/usr/bin/env bash
# Tests the backup tool with made-up data in throwaway Docker volumes; no real data, no R2 account.
# A local folder plays the role of R2, a small web server the role of healthchecks.io. Runs in the CI and by hand: bash infra/backup/test.sh
# shellcheck disable=SC2016  # single quotes on purpose: the container expands them
# In the containers, write every check as a command of its own: set -e ignores a failing "a && b"
# that is not the last command.
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash: do not rewrite container paths
cd "$(dirname "$0")"

IMAGE=heimserver-backup:test
# The same version as on the server
DB_IMAGE=$(sed -n 's/^ *image: &timescaledb //p' ../docker-compose.yml)
[ -n "$DB_IMAGE" ] || { echo "no TimescaleDB image in docker-compose.yml" >&2; exit 1; }
DB_URL=postgresql://pv_insight:test@hsbt-db/pv_insight
VOLUMES=(hsbt-mosquitto hsbt-ha hsbt-backups hsbt-remote hsbt-key)
MOUNTS=(-v hsbt-mosquitto:/data/mosquitto -v hsbt-ha:/data/homeassistant
  -v hsbt-backups:/backups -v hsbt-remote:/remote -v hsbt-key:/key)

cleanup() {
  docker rm -f -v hsbt-writer hsbt-db hsbt-restore hsbt-hc >/dev/null 2>&1 || true
  docker network rm hsbt >/dev/null 2>&1 || true
  docker volume rm "${VOLUMES[@]}" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup

sh_in() { docker run --rm -i "${MOUNTS[@]}" --entrypoint bash "$IMAGE" -euo pipefail -c "$1"; }
tool() {
  docker run --rm --network hsbt "${MOUNTS[@]}" -e DATABASE_URL="$DB_URL" \
    -e PV_TEST_URL=postgresql://pv_insight:test@hsbt-restore/pv_insight -e RCLONE_CONFIG_R2_TYPE=local -e R2_BUCKET=/remote \
    -e R2_ENDPOINT=x -e R2_ACCESS_KEY_ID=x -e R2_SECRET_ACCESS_KEY=x \
    -e BACKUP_AGE_RECIPIENT="$RECIPIENT" -e BACKUP_PING_URL=http://hsbt-hc/backup \
    -e RESTORE_TEST_PING_URL=http://hsbt-hc/restore-test "${EXTRA[@]}" "$IMAGE" "$@"
}
pings() { docker logs hsbt-hc 2>&1 | grep -c "GET $1 " || true; }  # pings <path>: how many so far
expect_ping() {  # expect_ping <path> <count before>: the log of the web server can lag a little
  for _ in $(seq 20); do
    [ "$(pings "$1")" -gt "$2" ] && return
    sleep 0.5
  done
  bad "no ping to $1"
}
start_db() {  # start_db <name>: a fresh, empty database
  docker rm -f -v "$1" >/dev/null 2>&1 || true
  docker run -d --name "$1" --network hsbt -e POSTGRES_USER=pv_insight -e POSTGRES_PASSWORD=test \
    -e POSTGRES_DB=pv_insight "$DB_IMAGE" >/dev/null
  for _ in $(seq 60); do
    docker exec "$1" pg_isready -q -h 127.0.0.1 -U pv_insight && return
    sleep 1
  done
  echo "$1 does not start" >&2
  return 1
}
db() { docker exec "$1" psql -X -v ON_ERROR_STOP=1 -At -U pv_insight -c "$2"; }  # db <name> <sql>
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1" >&2; exit 1; }
EXTRA=(-e BACKUP_OFFSITE=on)

docker build -q -t "$IMAGE" . >/dev/null
docker network create hsbt >/dev/null
# Answers every ping with 200; the requests show up in its log.
docker run -d --name hsbt-hc --network hsbt python:3.13-alpine python -u -c 'import http.server as h
class Ping(h.BaseHTTPRequestHandler):
    def do_GET(self): self.send_response(200); self.end_headers()
h.HTTPServer(("", 80), Ping).serve_forever()' >/dev/null
start_db hsbt-db
start_db hsbt-restore

sh_in 'age-keygen -o /key/key.txt 2>/dev/null
  echo "homeassistant:hash" >/data/mosquitto/passwd; chown -R 1883:1883 /data/mosquitto
  cd /data/homeassistant; mkdir .storage packages
  echo "{}" >.storage/auth; echo "{}" >.storage/core.config_entries; echo noise >home-assistant.log
  mkdir -p .cache/brands; echo icon >.cache/brands/icon.png; echo 42 >.ha_run.lock
  sqlite3 home-assistant_v2.db "PRAGMA journal_mode=WAL; CREATE TABLE states(id INTEGER PRIMARY KEY, v TEXT);
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<200000)
    INSERT INTO states(v) SELECT hex(randomblob(50)) FROM n;" >/dev/null'
# Like the logger's table: several chunks, and raw words as jsonb
db hsbt-db "CREATE TABLE measurements (time timestamptz PRIMARY KEY, pv_power_w integer, raw_words jsonb);
  SELECT create_hypertable('measurements', by_range('time', INTERVAL '1 day'));
  INSERT INTO measurements SELECT t, 4321, '{\"5016\": [4321, 0]}'
    FROM generate_series('2026-06-01'::timestamptz, '2026-06-08', INTERVAL '30 seconds') t" >/dev/null
RECIPIENT=$(sh_in 'age-keygen -y /key/key.txt')

# Home Assistant keeps writing while the backup runs.
docker run -d --name hsbt-writer "${MOUNTS[@]}" --entrypoint bash "$IMAGE" -c \
  '{ while sleep 0.02; do echo "INSERT INTO states(v) VALUES (hex(randomblob(50)));"; done; } |
   sqlite3 -cmd ".timeout 5000" /data/homeassistant/home-assistant_v2.db' >/dev/null
sleep 1

tool backup manual || bad "backup of a database in use"
expect_ping /backup 0
ok "backup of a database in use"
[ "$(docker inspect -f '{{.State.Running}}' hsbt-writer)" = true ] || bad "the writer was disturbed"
ok "the writer was not disturbed"

tool restore-test || bad "restore test"
expect_ping /restore-test 0
content="SELECT count(*), md5(string_agg(m::text, '' ORDER BY time)) FROM measurements m"
[ "$(db hsbt-db "$content")" = "$(db hsbt-restore "$content")" ] || bad "restored measurements"
[ "$(db hsbt-restore "SELECT count(*) FROM show_chunks('measurements')")" -ge 7 ] || bad "restored chunks"
ok "restore test, and the restored measurements are the same"

ROWS=$(db hsbt-db "SELECT count(*) FROM measurements")
sh_in "ROWS=$ROWS; "'mkdir /tmp/m /tmp/h
  age -d -i /key/key.txt /remote/mosquitto/manual/*.age | tar -xzf - -C /tmp/m
  age -d -i /key/key.txt /remote/homeassistant/manual/*.age | tar -xzf - -C /tmp/h
  mkdir /tmp/p; age -d -i /key/key.txt /remote/pv-insight/manual/*.age | tar -xzf - -C /tmp/p
  pg_restore --list /tmp/p/pv_insight.dump | grep -q " TABLE DATA public measurements "
  [ "$(cat /tmp/p/rows)" = "$ROWS" ]
  [ -s /tmp/p/timescaledb-version ]
  cmp /data/mosquitto/passwd /tmp/m/passwd
  [ "$(stat -c %u /tmp/m/passwd)" = 1883 ]
  [ "$(sqlite3 /tmp/h/home-assistant_v2.db "SELECT count(*) >= 200000 FROM states")" = 1 ]
  [ ! -e /tmp/h/home-assistant.log ]
  [ ! -e /tmp/h/packages ]
  [ ! -e /tmp/h/.cache ]
  [ ! -e /tmp/h/.ha_run.lock ]
  [ -z "$(find /backups -type f -perm /077)" ]' || bad "content of the encrypted copy"
ok "the encrypted copy can be decrypted and is complete"

sh_in 'cd /backups/mosquitto/manual; f=$(ls -- *.tar.gz)
  for i in $(seq 10 22); do
    cp "$f" "mosquitto-202001${i}T000000Z-manual.tar.gz"
    cp "/remote/mosquitto/manual/$f.age" "/remote/mosquitto/manual/mosquitto-202001${i}T000000Z-manual.tar.gz.age"
  done; echo keep >notes.txt'
tool backup manual 2>/dev/null || bad "second backup"
sh_in '[ "$(ls /backups/mosquitto/manual/*.tar.gz | wc -l)" = 10 ]
  [ "$(ls /remote/mosquitto/manual/*.age | wc -l)" = 10 ]
  [ -e /backups/mosquitto/manual/notes.txt ]
  [ "$(ls /backups/homeassistant/manual/*.tar.gz | wc -l)" = 2 ]
  ls /backups/mosquitto/manual/*.tar.gz | grep -vq 202001
  for d in /backups/mosquitto/manual /remote/mosquitto/manual; do
    if ls "$d" | grep -q 20200114; then exit 1; fi
    ls "$d" | grep -q 20200115
  done' || bad "retention"
ok "only the oldest backups are removed"

EXTRA=(-e BACKUP_OFFSITE=on -e R2_ENDPOINT=)
sh_in '[ ! -e /backups/mosquitto/daily ]' || bad "daily must not exist yet"
fails=$(pings /backup/fail)
if tool backup nightly 2>/dev/null; then bad "missing R2 settings must count as a failure"; fi
sh_in '[ "$(ls /backups/mosquitto/daily/*.tar.gz | wc -l)" = 1 ]' || bad "local copy without R2"
expect_ping /backup/fail "$fails"
ok "without R2 settings: local copy exists, run counts as failed"

# R2 can be read, but not written to, for example with a token that may only read.
EXTRA=(-e BACKUP_OFFSITE=on -e R2_BUCKET=/remote-read-only -v hsbt-remote:/remote-read-only:ro)
# The folders exist, so that only the upload fails and not the listing.
sh_in 'mkdir -p /remote/mosquitto/daily /remote/homeassistant/daily /remote/pv-insight/daily'
fails=$(pings /backup/fail)
sleep 1
if out=$(tool backup nightly 2>&1); then bad "a failed upload must count as a failure"; fi
grep -q 'upload to R2 failed, the local copy is kept' <<<"$out" || bad "failed upload: $out"
sh_in '[ "$(ls /backups/pv-insight/daily/*.tar.gz | wc -l)" = 2 ]
  [ -z "$(ls /remote/pv-insight/daily)" ]' || bad "local copy after a failed upload"
expect_ping /backup/fail "$fails"
ok "a failed upload raises the alarm and keeps the local copy"
EXTRA=(-e BACKUP_OFFSITE=on)

sleep 1
sh_in 'mv /data/homeassistant/.storage/auth /data/homeassistant/auth.away'
if tool backup manual 2>/dev/null; then bad "a broken source must count as a failure"; fi
sh_in 'mv /data/homeassistant/auth.away /data/homeassistant/.storage/auth
  [ "$(ls /backups/homeassistant/manual/*.tar.gz | wc -l)" = 2 ]
  [ "$(ls /backups/mosquitto/manual/*.tar.gz | wc -l)" = 10 ]' || bad "sources are independent"
ok "a broken source fails the run, but not the other source"

docker rm -f hsbt-writer >/dev/null
sleep 1
tool backup manual 2>/dev/null || bad "backup while Home Assistant is stopped"
ok "backup while Home Assistant is stopped"

start_db hsbt-restore
sh_in 'cd /backups/pv-insight/manual; f=$(ls -- *.tar.gz | tail -n1)
  mkdir /tmp/p; tar -xzf "$f" -C /tmp/p; echo 999999999 >/tmp/p/rows
  g=pv-insight-29990101T000000Z-manual.tar.gz; tar -C /tmp/p -czf "$g" .
  echo "tar $(sha256sum "$g" | cut -d" " -f1)" >"$g.sha256"'
EXTRA=(-e BACKUP_OFFSITE=off -e BACKUP_SOURCES=pv-insight)
if out=$(tool restore-test 2>&1); then bad "missing rows must be noticed"; fi
grep -q 'instead of at least 999999999' <<<"$out" || bad "missing rows: $out"
EXTRA=(-e BACKUP_OFFSITE=on)
sh_in 'rm /backups/pv-insight/manual/pv-insight-2999*'
ok "missing rows are noticed"

docker stop hsbt-db >/dev/null
if tool backup manual 2>/dev/null; then bad "an unreachable database must count as a failure"; fi
sh_in '[ "$(ls /backups/pv-insight/manual/*.tar.gz | wc -l)" = 4 ]
  [ "$(ls /backups/homeassistant/manual/*.tar.gz | wc -l)" = 4 ]' || bad "unreachable database"
ok "an unreachable database fails the run, but not the other sources"

sh_in 'rm "$(ls /remote/homeassistant/manual/*.age | tail -n1)"'
EXTRA=(-e BACKUP_OFFSITE=on -e BACKUP_SOURCES=homeassistant)
fails=$(pings /restore-test/fail)
if out=$(tool restore-test 2>&1); then bad "a missing copy in R2 must be noticed"; fi
grep -q 'copy in R2 is missing or changed' <<<"$out" || bad "missing copy in R2: $out"
expect_ping /restore-test/fail "$fails"
EXTRA=(-e BACKUP_OFFSITE=on)
ok "a missing copy in R2 is noticed and raises the alarm"

sh_in 'f=$(ls /backups/mosquitto/manual/*.tar.gz | tail -n1); echo x >>"$f"'
if out=$(tool restore-test 2>&1); then bad "a damaged backup must be noticed"; fi
grep -q 'checksum of the local copy is wrong' <<<"$out" || bad "damaged backup: $out"
ok "a damaged backup is noticed"

echo "All tests passed."
