# 0007 – One nightly backup for everything outside TopStack

- **Status:** accepted
- **Date:** 2026-12-13

## Context

Mosquitto and Home Assistant run since 2026-12-13 and are not backed up. If the disk fails, the MQTT
users, the Home Assistant accounts, integrations and history are lost. Two more sources follow: the
TimescaleDB of `pv-insight`, whose data cannot be collected again, and ArkRaider, which already writes
its own daily SQLite copies and expects a backup target from this repo (its ADR-0004).

TopStack has a proven backup (its ADR-0016): a nightly dump in a throwaway container, a local copy, an
encrypted copy in Cloudflare R2, an automatic restore test, alerts via healthchecks.io.
`pv-insight` has already decided to use the same pattern, with the scripts in this repo.

## What gets saved

| Source | Content | How | Since |
| --- | --- | --- | --- |
| Mosquitto | `passwd`, retained messages | Copy of `data/mosquitto` | Step 1 |
| Home Assistant | `.storage` (accounts, integrations, helpers), `secrets.yaml` if present | Copy of `data/homeassistant` without logs and caches | Step 1 |
| Home Assistant history | `home-assistant_v2.db` | SQLite online backup, because a plain copy of a running database can be broken | Step 1 |
| `pv-insight` | TimescaleDB | `pg_dump` with the same PostgreSQL major version as the database | Step 2, with the logger |
| ArkRaider | SQLite copies from `data/backups` | Copy; ArkRaider makes them itself | Step 3, when it runs on the server |

Not included: everything that is in git, container images, and TopStack, which keeps its own backup.

## Options

1. **Pattern of TopStack, moved into this repo** – known, tested, the server cannot read its own
   copies outside the house; but every backup is a full copy.
2. **restic** – saves only changes, has retention and checks built in; but the key to read and delete
   all backups has to be on the server, and it is a second tool next to TopStack's.
3. **Home Assistant's own backup** – no extra code for Home Assistant; but it does not cover the other
   sources, and it is configured in the UI instead of in git.

## Decision

We choose **option 1**:

- A container `backup` in `infra/backup/` (profile `ops`) with one small script per source. A systemd
  timer starts it every night at 03:45, after TopStack's backup at 03:30. Nothing else is installed on
  the host.
- Copies: local in `~/heimserver-backups` and encrypted with `age` in Cloudflare R2. The private key
  is only in Peter's password manager, never on the server.
- Retention per source: 7 daily, 4 weekly, 6 monthly, 10 made by hand.
- One R2 bucket `heimserver-backups` with one folder per source, separate from TopStack's bucket, with
  an access key that is only valid for this bucket.
- The services keep running during the backup.
- A failing source does not stop the others, but the run counts as failed.
- healthchecks.io raises the alarm if a run fails or does not happen.

## Restore test

A backup only counts once it has been restored.

- **Automatically, every month:** unpack the newest backup in a throwaway container, check the
  SQLite files with `PRAGMA integrity_check`, look for the files that must exist, restore the
  TimescaleDB dump into an empty database and compare row counts. Also compare the checksum of the R2
  copy.
- **By hand, once per source:** download the R2 copy to another PC, decrypt it with the private key
  and start the service from it. Only this shows that the key fits.

## Consequences

- At most one day of data is lost. For the PV values that is a gap that cannot be filled.
- The R2 credentials, the public `age` key and the ping URLs go into `.env` on the server.
- If the private key is lost, the copies in R2 are worthless. The local copies are not encrypted.
- Somebody who takes over the server can delete the copies in R2, but not read them. A lock on the
  bucket against deletion is a possible later step.
- The size of the PV dumps grows over the years; check it once a year against the free quota of R2.

## To check while building

- Done: the Home Assistant database is copied while it is in use. SQLite needs a writable folder for its
  lock files, so this folder is not mounted read-only; the script itself only reads.
- Done: the extra steps that TimescaleDB needs for a restore. The restore test starts an empty database
  in its own throwaway container, with the same image as the real one. The version of TimescaleDB is
  saved next to the dump, because a restore needs the same version.
