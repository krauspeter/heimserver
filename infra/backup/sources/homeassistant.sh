# Home Assistant: accounts, integrations, helpers (.storage) and the history database.
# configuration.yaml, packages/ and dashboards/ come from git and are not part of the backup.
# shellcheck shell=bash

HA_DB=home-assistant_v2.db

collect_homeassistant() {  # collect_homeassistant <target folder>
  local src=/data/homeassistant
  tar -C "$src" --numeric-owner -cf - \
    --exclude="./$HA_DB*" --exclude='./*.log*' --exclude='./backups' --exclude='./deps' \
    --exclude='./tts' --exclude='__pycache__' --exclude='./.cache' --exclude='./.ha_run.lock' \
    --exclude='./configuration.yaml' \
    --exclude='./packages' --exclude='./dashboards' . | tar -C "$1" --numeric-owner -xf -
  if [ -f "$src/$HA_DB" ]; then
    # The database is in use. VACUUM INTO reads it in a single transaction and writes a consistent
    # copy; a plain file copy could be broken.
    sqlite3 -cmd '.timeout 30000' "file:$src/$HA_DB?mode=ro" "VACUUM INTO '$1/$HA_DB'"
  fi
}

verify_homeassistant() {  # verify_homeassistant <unpacked folder>
  local f result
  for f in .storage/auth .storage/core.config_entries; do
    [ -s "$1/$f" ] || { log "  $f is missing or empty"; return 1; }
  done
  [ -f "$1/$HA_DB" ] || { log "  $HA_DB is missing"; return 1; }
  result=$(sqlite3 "$1/$HA_DB" 'PRAGMA integrity_check')
  [ "$result" = ok ] || { log "  integrity check of $HA_DB: $result"; return 1; }
}
