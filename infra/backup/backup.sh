#!/usr/bin/env bash
# Backups of the home server (ADR 0007). Runs in the container "backup" of infra/docker-compose.yml;
# call it through infra/ops/backup.sh:
#   backup [nightly|manual]   save every source, copy it to R2 (encrypted), remove old backups
#   restore-test              unpack the newest backup of every source and check it
#   list                      show the backups, local and in R2
#
# Layout, local (/backups, not encrypted, mode 600) and in R2 (encrypted with age):
#   <source>/daily     7   every night
#   <source>/weekly    4   additionally on Sundays
#   <source>/monthly   6   additionally on the 1st
#   <source>/manual   10   made by hand
#
# A new source is a file in sources/ with collect_<name> and verify_<name>, plus its name in SOURCES.
# If it also has restore_<name>, the restore test calls that after verify_<name>.
set -euo pipefail

SOURCES=${BACKUP_SOURCES:-mosquitto homeassistant pv-insight}
BACKUP_UID=${BACKUP_UID:-1000}
BACKUP_GID=${BACKUP_GID:-1000}
BACKUP_OFFSITE=${BACKUP_OFFSITE:-on}  # off = local copy only (tests, first setup)
R2_BUCKET=${R2_BUCKET:-heimserver-backups}
AGE_RECIPIENT=${BACKUP_AGE_RECIPIENT:-}
declare -A KEEP=([daily]=7 [weekly]=4 [monthly]=6 [manual]=10)

export RCLONE_CONFIG_R2_TYPE=${RCLONE_CONFIG_R2_TYPE:-s3}
export RCLONE_CONFIG_R2_PROVIDER=Cloudflare
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
export RCLONE_CONFIG_R2_ENDPOINT=${R2_ENDPOINT:-}
export RCLONE_CONFIG_R2_ACCESS_KEY_ID=${R2_ACCESS_KEY_ID:-}
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=${R2_SECRET_ACCESS_KEY:-}

umask 077
# Temporary files need no cleanup: the container is thrown away after every run.
WORK=$(mktemp -d)

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

for s in $SOURCES; do
  # shellcheck source=/dev/null
  . "/usr/local/lib/backup/sources/$s.sh"
done

ping() {  # ping <url> [/fail]; a failing ping does not fail the backup
  [ -n "$1" ] || return 0
  curl -fsS -m 10 --retry 3 "$1${2:-}" >/dev/null || log "ping to healthchecks.io failed"
}

offsite() { [ "$BACKUP_OFFSITE" != off ]; }

offsite_ready() {
  local name ok=0
  for name in BACKUP_AGE_RECIPIENT R2_ENDPOINT R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY; do
    [ -n "${!name:-}" ] || { log "$name is missing in .env"; ok=1; }
  done
  return $ok
}

sum() { sha256sum "$1" | cut -d' ' -f1; }

# Only files this script has written itself, newest first.
names() { grep -E '^[a-z-]+-[0-9]{8}T[0-9]{6}Z-(nightly|manual)\.tar\.gz' | sort -r || true; }

prune() {  # prune <source> <tier>
  local f list src=$1 tier=$2
  list=$(find "/backups/$src/$tier" -maxdepth 1 -name '*.tar.gz' -printf '%f\n' | names | tail -n +$((KEEP[$tier] + 1)))
  for f in $list; do
    log "  removing local $tier/$f"
    rm -f "/backups/${src:?}/${tier:?}/${f:?}" "/backups/${src:?}/${tier:?}/${f:?}.sha256"
  done
}

prune_r2() {  # prune_r2 <source> <tier>
  local f list src=$1 tier=$2
  list=$(rclone lsf "r2:$R2_BUCKET/$src/$tier/" --include '*.tar.gz.age') || return 1
  for f in $(names <<<"$list" | tail -n +$((KEEP[$tier] + 1))); do
    log "  removing in R2 $tier/$f"
    rclone deletefile "r2:$R2_BUCKET/${src:?}/${tier:?}/${f:?}" || return 1
  done
}

# Runs in a subshell with set -e, see run_each.
save() {  # save <source> <reason>
  local src=$1 reason=$2 name dir tier rc=0 tiers=(manual)
  if [ "$reason" = nightly ]; then
    tiers=(daily)
    [ "$(date -u +%u)" != 7 ] || tiers+=(weekly)
    [ "$(date -u +%d)" != 01 ] || tiers+=(monthly)
  fi
  name="$src-$(date -u +%Y%m%dT%H%M%SZ)-$reason.tar.gz"
  dir="$WORK/$src"
  mkdir "$dir"
  "collect_$src" "$dir"
  "verify_$src" "$dir"
  tar -C "$dir" --numeric-owner -czf "$WORK/$name" .

  # The local copy comes first: it must exist even if R2 cannot be reached or is not set up yet.
  for tier in "${tiers[@]}"; do
    mkdir -p "/backups/$src/$tier"
    cp "$WORK/$name" "/backups/$src/$tier/$name.partial"
    mv "/backups/$src/$tier/$name.partial" "/backups/$src/$tier/$name"
    printf 'tar %s\n' "$(sum "$WORK/$name")" >"/backups/$src/$tier/$name.sha256"
  done
  log "  saved $name ($(du -h "$WORK/$name" | cut -f1)) in ${tiers[*]}"

  if offsite; then
    if offsite_ready; then
      age -r "$AGE_RECIPIENT" -o "$WORK/$name.age" "$WORK/$name"
      for tier in "${tiers[@]}"; do
        if rclone copyto "$WORK/$name.age" "r2:$R2_BUCKET/$src/$tier/$name.age"; then
          printf 'age %s\n' "$(sum "$WORK/$name.age")" >>"/backups/$src/$tier/$name.sha256"
        else
          log "  upload to R2 failed, the local copy is kept"
          rc=1
        fi
      done
    else
      log "  no copy in R2, the local copy is kept"
      rc=1
    fi
  fi

  for tier in "${tiers[@]}"; do
    prune "$src" "$tier"
    if offsite && [ $rc = 0 ]; then prune_r2 "$src" "$tier" || rc=1; fi
  done
  return $rc
}

check() {  # check <source>: unpack the newest backup and look inside
  local src=$1 file dir want got tier
  # %P is <tier>/<name>; sort by the name, it starts with the time
  file=$(find "/backups/$src" -mindepth 2 -name '*.tar.gz' -printf '%f %P\n' | sort -r | head -n1 | cut -d' ' -f2)
  [ -n "$file" ] || { log "  no backup found"; return 1; }
  log "  testing $file"
  want=$(sed -n 's/^tar //p' "/backups/$src/$file.sha256")
  got=$(sum "/backups/$src/$file")
  [ "$want" = "$got" ] || { log "  checksum of the local copy is wrong"; return 1; }
  dir="$WORK/test-$src"
  mkdir "$dir"
  tar -C "$dir" -xzf "/backups/$src/$file"
  "verify_$src" "$dir"
  if declare -F "restore_$src" >/dev/null; then "restore_$src" "$dir"; fi
  if offsite; then
    offsite_ready
    tier=${file%%/*}
    want=$(sed -n 's/^age //p' "/backups/$src/$file.sha256")
    # Empty if the copy is missing, so that the message below is logged.
    got=$(rclone cat "r2:$R2_BUCKET/$src/$tier/${file##*/}.age" | sha256sum | cut -d' ' -f1) || got=""
    [ -n "$want" ] && [ "$want" = "$got" ] || { log "  copy in R2 is missing or changed"; return 1; }
  fi
  log "  ok"
}

run_each() {  # run_each <function> <ping url> [args]: one failing source does not stop the others
  local fn=$1 url=$2 s rc failed=""
  shift 2
  for s in $SOURCES; do
    log "$fn: $s"
    set +e
    (set -e; "$fn" "$s" "$@")
    rc=$?
    set -e
    [ $rc = 0 ] || { log "  FAILED: $s"; failed+=" $s"; }
  done
  chown -R "$BACKUP_UID:$BACKUP_GID" /backups
  if [ -n "$failed" ]; then
    log "failed:$failed"
    ping "$url" /fail
    return 1
  fi
  log "done"
  ping "$url"
}

list() {
  local s
  for s in $SOURCES; do
    echo "== $s (local)"
    if [ -d "/backups/$s" ]; then find "/backups/$s" -name '*.tar.gz' -printf '%P  %k KB\n' | sort -r; fi
    if offsite && offsite_ready; then
      echo "== $s (R2)"
      rclone lsf -R --files-only "r2:$R2_BUCKET/$s/" | sort -r
    fi
  done
}

case "${1:-}" in
  backup)
    reason=${2:-manual}
    case "$reason" in nightly | manual) ;; *) log "unknown reason '$reason'"; exit 2 ;; esac
    run_each save "${BACKUP_PING_URL:-}" "$reason"
    ;;
  restore-test) run_each check "${RESTORE_TEST_PING_URL:-}" ;;
  list) list ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
