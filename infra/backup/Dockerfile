# Backup tool of the home server (ADR 0007). Built on the server by infra/ops/install-backup.sh.
# rclone from the official image, because Debian's version asks R2 for something it does not support
# after an upload (found in TopStack). Dependabot keeps the versions up to date.
FROM rclone/rclone:1.76.1 AS rclone

# Debian 13 has the PostgreSQL 17 client, which fits the database of pv-insight (PostgreSQL 17).
FROM debian:13-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends age ca-certificates curl postgresql-client-17 sqlite3

COPY --from=rclone /usr/local/bin/rclone /usr/local/bin/rclone
# The connection comes from environment variables; the empty file avoids a notice on every call.
RUN touch /etc/rclone.conf
ENV RCLONE_CONFIG=/etc/rclone.conf

COPY backup.sh /usr/local/bin/backup
COPY sources/ /usr/local/lib/backup/sources/
RUN chmod 755 /usr/local/bin/backup

ENTRYPOINT ["/usr/local/bin/backup"]
CMD ["list"]
