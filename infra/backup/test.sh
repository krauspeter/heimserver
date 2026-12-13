#!/usr/bin/env bash
# Tests the backup tool with made-up data in throwaway Docker volumes; no real data, no R2 account.
# A local folder plays the role of R2. Runs in the CI and by hand: bash infra/backup/test.sh
# shellcheck disable=SC2016  # single quotes on purpose: the container expands them
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash: do not rewrite container paths
cd "$(dirname "$0")"

IMAGE=heimserver-backup:test
VOLUMES=(hsbt-mosquitto hsbt-ha hsbt-backups hsbt-remote hsbt-key)
MOUNTS=(-v hsbt-mosquitto:/data/mosquitto -v hsbt-ha:/data/homeassistant
  -v hsbt-backups:/backups -v hsbt-remote:/remote -v hsbt-key:/key)

cleanup() {
  docker rm -f hsbt-writer >/dev/null 2>&1 || true
  docker volume rm "${VOLUMES[@]}" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup

sh_in() { docker run --rm -i "${MOUNTS[@]}" --entrypoint bash "$IMAGE" -euo pipefail -c "$1"; }
tool() {
  docker run --rm "${MOUNTS[@]}" -e RCLONE_CONFIG_R2_TYPE=local -e R2_BUCKET=/remote \
    -e R2_ENDPOINT=x -e R2_ACCESS_KEY_ID=x -e R2_SECRET_ACCESS_KEY=x \
    -e BACKUP_AGE_RECIPIENT="$RECIPIENT" "${EXTRA[@]}" "$IMAGE" "$@"
}
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1" >&2; exit 1; }
EXTRA=(-e BACKUP_OFFSITE=on)

docker build -q -t "$IMAGE" . >/dev/null

sh_in 'age-keygen -o /key/key.txt 2>/dev/null
  echo "homeassistant:hash" >/data/mosquitto/passwd; chown -R 1883:1883 /data/mosquitto
  cd /data/homeassistant; mkdir .storage packages
  echo "{}" >.storage/auth; echo "{}" >.storage/core.config_entries; echo noise >home-assistant.log
  sqlite3 home-assistant_v2.db "PRAGMA journal_mode=WAL; CREATE TABLE states(id INTEGER PRIMARY KEY, v TEXT);
    WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<200000)
    INSERT INTO states(v) SELECT hex(randomblob(50)) FROM n;" >/dev/null'
RECIPIENT=$(sh_in 'age-keygen -y /key/key.txt')

# Home Assistant keeps writing while the backup runs.
docker run -d --name hsbt-writer "${MOUNTS[@]}" --entrypoint bash "$IMAGE" -c \
  '{ while sleep 0.02; do echo "INSERT INTO states(v) VALUES (hex(randomblob(50)));"; done; } |
   sqlite3 -cmd ".timeout 5000" /data/homeassistant/home-assistant_v2.db' >/dev/null
sleep 1

tool backup manual || bad "backup of a database in use"
ok "backup of a database in use"
[ "$(docker inspect -f '{{.State.Running}}' hsbt-writer)" = true ] || bad "the writer was disturbed"
ok "the writer was not disturbed"

tool restore-test || bad "restore test"
ok "restore test"

sh_in 'mkdir /tmp/m /tmp/h
  age -d -i /key/key.txt /remote/mosquitto/manual/*.age | tar -xzf - -C /tmp/m
  age -d -i /key/key.txt /remote/homeassistant/manual/*.age | tar -xzf - -C /tmp/h
  cmp /data/mosquitto/passwd /tmp/m/passwd
  [ "$(stat -c %u /tmp/m/passwd)" = 1883 ]
  [ "$(sqlite3 /tmp/h/home-assistant_v2.db "SELECT count(*) >= 200000 FROM states")" = 1 ]
  [ ! -e /tmp/h/home-assistant.log ] && [ ! -e /tmp/h/packages ]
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
  ls /backups/mosquitto/manual/*.tar.gz | grep -vq 202001' || bad "retention"
ok "only the oldest backups are removed"

EXTRA=(-e BACKUP_OFFSITE=on -e R2_ENDPOINT=)
sh_in '[ ! -e /backups/mosquitto/daily ]' || bad "daily must not exist yet"
if tool backup nightly 2>/dev/null; then bad "missing R2 settings must count as a failure"; fi
sh_in '[ "$(ls /backups/mosquitto/daily/*.tar.gz | wc -l)" = 1 ]' || bad "local copy without R2"
ok "without R2 settings: local copy exists, run counts as failed"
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

sh_in 'f=$(ls /backups/mosquitto/manual/*.tar.gz | tail -n1); echo x >>"$f"'
if tool restore-test 2>/dev/null; then bad "a damaged backup must be noticed"; fi
ok "a damaged backup is noticed"

echo "All tests passed."
