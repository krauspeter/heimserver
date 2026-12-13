#!/usr/bin/env bash
# Builds the backup image and sets up the timers. Run on the server, can be repeated:
#   infra/ops/install-backup.sh
# Repeat it after a git pull that changed infra/backup/ or infra/ops/.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=$(cd .. && pwd)
user=$(id -un)
[ "$user" != root ] || { echo "Please run as your own user, not with sudo." >&2; exit 1; }

docker compose --profile ops build --pull backup
for unit in ops/systemd/*; do
  sed -e "s|@REPO@|$repo|" -e "s|@USER@|$user|" "$unit" |
    sudo tee "/etc/systemd/system/$(basename "$unit")" >/dev/null
done
sudo systemctl daemon-reload
sudo systemctl enable --now heimserver-backup.timer heimserver-restore-test.timer
systemctl list-timers 'heimserver-*' --no-pager
