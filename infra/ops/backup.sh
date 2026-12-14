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
exec docker compose --profile ops run --rm -T backup "$@"
