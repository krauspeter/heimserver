#!/usr/bin/env bash
# Runs the backup tool on the server, from any folder:
#   infra/ops/backup.sh backup manual   save now
#   infra/ops/backup.sh restore-test    check the newest backups
#   infra/ops/backup.sh list            show all backups
set -euo pipefail
cd "$(dirname "$0")/.."
# Create the folder here, otherwise Docker creates it as root.
mkdir -p ../../heimserver-backups
chmod 700 ../../heimserver-backups
if [ "${1:-}" = restore-test ]; then
  # A fresh, empty database for the dump of pv-insight; the real one is not touched.
  remove_test_database() { docker compose --profile ops rm --stop --force --volumes pv-insight-restore-test; }
  trap remove_test_database EXIT
  remove_test_database
  # If it does not start, go on: the other sources are still checked, and the failed check of
  # pv-insight raises the alert.
  docker compose --profile ops up --detach --wait pv-insight-restore-test ||
    echo "The empty database for pv-insight does not start" >&2
fi
docker compose --profile ops run --rm -T backup "$@"
