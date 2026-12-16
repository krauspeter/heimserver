# infra – Compose stack on the home server

| Service | Image | Purpose |
| --- | --- | --- |
| `mosquitto` | `eclipse-mosquitto:2` | MQTT broker, port 1883 in the LAN, no anonymous access |
| `homeassistant` | `ghcr.io/home-assistant/home-assistant:stable` | Dashboards, push notifications, MQTT discovery |
| `pv-insight` | `ghcr.io/krauspeter/pv-insight`, fixed version | PV data logger, reads the inverter every 30 s |
| `pv-insight-db` | `timescale/timescaledb`, fixed version | Database of `pv-insight`, not reachable from the home network |

Decision and alternatives: [ADR-0002](../docs/adr/0002-mosquitto-home-assistant.md).

## How the files get onto the server

The server has a clone of this repo in `~/heimserver`. **Deploy = `git pull` + restart.**
Nothing is edited by hand on the server, except the secrets listed below.

```
infra/
├── docker-compose.yml
├── backup/                     backup container: script, one file per source, test
├── ops/                        scripts for the server, systemd timers
├── mosquitto/
│   ├── mosquitto.conf          mounted read-only
│   └── acl                     mounted read-only, one block per MQTT user
└── homeassistant/
    ├── configuration.yaml      mounted read-only into /config
    ├── packages/               one file per project (homeassistant: packages)
    └── dashboards/             YAML dashboards (lovelace: dashboards)
data/                           git-ignored, created on the server
├── mosquitto/                  retained messages + passwd (password file)
├── homeassistant/              HA's /config: .storage, database, logs
└── pv-insight/                 database of pv-insight
```

Everything HA writes at runtime (users, integrations, history) stays in `data/homeassistant`.
The repo only contains what we want to review and version.

## Secrets (never in git, never in a chat)

| Secret | Where it lives | Who enters it |
| --- | --- | --- |
| MQTT passwords | `data/mosquitto/passwd` (hashed) | Peter, with `mosquitto_passwd` on the server |
| MQTT password for HA | HA UI (stored in `data/homeassistant/.storage`) | Peter, in the browser |
| MQTT password for a device | the device's firmware secrets (e.g. aquapilot `secrets.h`) | Peter, on the PC |
| Inverter address, database password and heartbeat URL of `pv-insight` | `.env.pv-insight` in the repo folder | Peter, on the server |
| R2 access key, healthchecks.io URLs | `.env` in the repo folder | Peter, on the server |
| Private `age` key for the backups | password manager only, **never on the server** | Peter |

## First start

Done on 2026-12-13; only needed again for a new server. On the server.

### 1. Let the network come up before Docker

Added on 2026-12-16, after the server had already been running. The Debian installer writes the wired
interface as `allow-hotplug`. Then `network-online.target` is reached before DHCP has given the server
an address, and Docker starts the containers too early. They find no DNS server in the host's
`/etc/resolv.conf`, fall back to `127.0.0.1` on the host, where none is running, and keep this until
they are created again. Containers in their own network then cannot look up any name: after a reboot,
`pv-insight` could no longer reach healthchecks.io. Home Assistant uses the host network and is not
affected.

The interface must be listed as `auto`, not as `allow-hotplug`:

```bash
grep -E '^(auto|allow-hotplug) ' /etc/network/interfaces
```

If it says `allow-hotplug enp1s0` (the name can differ), keep a copy and change it:

```bash
sudo cp /etc/network/interfaces /etc/network/interfaces.bak
```

```bash
sudo sed -i 's/^allow-hotplug enp1s0$/auto enp1s0/' /etc/network/interfaces
```

It takes effect at the next boot. Do not restart `networking` over SSH: if the network does not come
up, only the console is left to put the copy back. After the reboot, `Network is Online` must come
after the addresses of `enp1s0`:

```bash
sudo journalctl -b -o short-precise --no-pager | grep -E 'Network is Online|Started docker.service|enp1s0: (leased|adding address)'
```

Once the stack runs, `ExtServers` must list the DNS servers of the router, not `host(127.0.0.1)`:

```bash
docker compose -f infra/docker-compose.yml exec pv-insight cat /etc/resolv.conf
```

If a container shows `host(127.0.0.1)` anyway, create it again, e.g.
`docker compose -f infra/docker-compose.yml up -d --force-recreate pv-insight`.

### 2. Free port 1883

Only if an old TopStack broker is still there; a new server can skip this step.

TopStack used to start its own, unused broker on port 1883
([ADR-0005](../docs/adr/0005-one-mqtt-broker.md)). Do not start this stack before that one is gone.

Check that production runs a TopStack release without the broker. The list must **not** contain
`mqtt`; otherwise stop here, because the next TopStack update would start the broker again:

```bash
docker compose -f ~/topstack/infra/docker-compose.yml --env-file ~/topstack/infra/.env config --services
```

In Uptime Kuma, delete the monitor `MQTT`; otherwise it reports an outage. Then remove the old
container, which Compose leaves running:

```bash
docker rm -f topstack-mqtt-1
```

The port is free when this prints nothing:

```bash
ss -ltn | grep 1883
```

### 3. Start the stack

```bash
git clone https://github.com/krauspeter/heimserver.git ~/heimserver
```

```bash
cd ~/heimserver
```

```bash
docker compose -f infra/docker-compose.yml pull
```

Create the password file and the users (asks for each password twice, nothing is echoed):

```bash
docker compose -f infra/docker-compose.yml run --rm mosquitto mosquitto_passwd -c /mosquitto/data/passwd homeassistant
```

```bash
docker compose -f infra/docker-compose.yml run --rm mosquitto mosquitto_passwd /mosquitto/data/passwd ap1
```

`-c` creates the file and is only used for the first user; it would overwrite an existing file.

Create the settings of `pv-insight`: steps 1 to 3 of [its first start](#first-start-1), otherwise its
database does not start. Then start everything:

```bash
docker compose -f infra/docker-compose.yml up -d
```

Then open `http://<server>:8123`, create the HA owner account and continue with
[MQTT integration](#mqtt-integration).

## Add a new MQTT user

1. Add a `user <name>` block to `mosquitto/acl`, commit, `git pull` on the server.
2. Add the password on the server (without `-c`):
   `docker compose -f infra/docker-compose.yml run --rm mosquitto mosquitto_passwd /mosquitto/data/passwd <name>`
3. `docker compose -f infra/docker-compose.yml restart mosquitto`

## MQTT integration

The broker connection is set up in the HA UI, not in YAML:

1. *Settings → Devices & services → Add integration → MQTT*
2. Broker `127.0.0.1` (HA runs in the host network), port `1883`, user `homeassistant`.
3. *MQTT → Configure → Re-configure MQTT → Next*: **Enable discovery** is on and the
   **discovery prefix** is `homeassistant` (both are the defaults).

Check: *MQTT → Configure → Listen to a topic* `aquapilot/#` shows the device's messages.

## Deploy a change

```bash
git pull
```

```bash
docker compose -f infra/docker-compose.yml restart homeassistant
```

```bash
docker compose -f infra/docker-compose.yml exec homeassistant hass --script check_config -c /config
```

The check comes after the restart: `configuration.yaml` is mounted as a single file, and the running
container can still see the old version after a `git pull`. If the check fails, Home Assistant runs in
recovery mode until the file is fixed.

After a new version of `pv-insight`: see [below](#update).

After a change to `mosquitto/`: `docker compose -f infra/docker-compose.yml restart mosquitto`.

## Backups

Decision and retention: [ADR-0007](../docs/adr/0007-backups.md). Every night at 03:45 the container
`backup` saves Mosquitto, Home Assistant and the database of `pv-insight` to `~/heimserver-backups` and,
encrypted, to Cloudflare R2.

| Task | Command, in `~/heimserver` |
| --- | --- |
| Save now | `infra/ops/backup.sh backup manual` |
| Check the newest backups (also runs monthly) | `infra/ops/backup.sh restore-test` |
| List all backups | `infra/ops/backup.sh list` |
| Log of the last night | `journalctl -u heimserver-backup -n 50` |

### Set up, part 1: local copies

```bash
cp -n .env.example .env && chmod 600 .env
```

Set `BACKUP_OFFSITE=off` in `.env` (`nano .env`) and check that `id -u` and `id -g` both print 1000.
The database of `pv-insight` must be running, see [its first start](#first-start-1).

For the alerts, create two checks at healthchecks.io: one for the backup (period 1 day, grace 2 hours)
and one for the restore test (period 1 month, grace 2 days). Their ping URLs go into `.env` as
`BACKUP_PING_URL` and `RESTORE_TEST_PING_URL`. **Without them, nobody notices a failed backup.**

Then build the container, start the timers and save once:

```bash
infra/ops/install-backup.sh
```

```bash
infra/ops/backup.sh backup manual && infra/ops/backup.sh restore-test
```

### Set up, part 2: encrypted copies in R2

Part 1 must work first. The steps are the same as for TopStack, but with a bucket of its own.

**1. Cloudflare R2**, on the PC in the browser:

1. Cloudflare dashboard → **R2 Object Storage**. It is already activated for TopStack; 10 GB a month
   are free.
2. **Create bucket**: name `heimserver-backups`, under **Location** choose *Specify jurisdiction* →
   **European Union (EU)**.
3. In the bucket → **Settings** → **Object lifecycle rules** → **Add rule**: delete all objects after
   **200 days**. The script removes old copies itself; the rule is only the safety net. Copies made by
   hand (`manual`) that are older than 200 days are then only kept on the server.
4. R2 → **Manage API tokens** → **Create Account API token**: name `heimserver-backup`, permission
   **Object Read & Write**, **Apply to specific buckets only** → `heimserver-backups`.
5. Put the **Access Key ID**, the **Secret Access Key** and the endpoint for the EU,
   `https://<account id>.eu.r2.cloudflarestorage.com`, into the password manager. Cloudflare shows the
   secret only once.

**2. Key pair**, on the PC, never on the server. It is made with the same version of `age` as in the
backup container, in a throwaway container. Nothing is stored. In PowerShell, with Docker Desktop
running:

```powershell
docker run --rm debian:13-slim sh -c "apt-get update -qq && apt-get install -y -qq age >/dev/null && age-keygen"
```

Do not use `age-keygen` from a newer `age` here: from version 1.4 it can make post-quantum keys
(`age1pq1…`), and the backup then fails with `age-plugin-pq: executable file not found`.

The output has three lines: `# created: …`, `# public key: age1…` and `AGE-SECRET-KEY-1…`.

- Put **all three lines** into the password manager as one note, "heimserver backup key". Print it as
  well and keep it in a safe place: without it, the copies in R2 are worthless.
- Close the PowerShell window afterwards.
- Only the public key (`age1…`) goes to the server, into `.env`.

**3. Settings**, on the server, with `nano .env`:

```
BACKUP_OFFSITE=on
BACKUP_AGE_RECIPIENT=age1…
R2_ENDPOINT=https://<account id>.eu.r2.cloudflarestorage.com
R2_ACCESS_KEY_ID=…
R2_SECRET_ACCESS_KEY=…
```

`R2_BUCKET` stays `heimserver-backups`.

**4. Save and test**, on the server:

```bash
infra/ops/backup.sh backup manual
```

```bash
infra/ops/backup.sh list
```

```bash
infra/ops/backup.sh restore-test
```

Every source must be listed under `(local)` and under `(R2)`, and the test must end with `ok` for every
source and `done`. It also compares the checksum of the copy in R2.

**5. Check the key once for every source** (`mosquitto`, `homeassistant`, `pv-insight`): follow
[Restore from R2](#restore-from-r2) up to the list of the files. Only this shows that the key in the
password manager fits. For `pv-insight`, also restore it once into a second database, as a test, see
[its steps](#restore-the-database).

### Restore

The copies in `~/heimserver-backups` can be used directly. If they are gone, take the copy from R2,
see [below](#restore-from-r2).

On the server, with Home Assistant as the example (Mosquitto works the same way). The old folder is
kept until everything works:

```bash
docker compose -f infra/docker-compose.yml stop homeassistant
sudo mv data/homeassistant data/homeassistant.old
sudo mkdir data/homeassistant
sudo tar -C data/homeassistant --numeric-owner -xzf <backup>.tar.gz
docker compose -f infra/docker-compose.yml up -d --force-recreate homeassistant
```

The database of `pv-insight` needs [other steps](#restore-the-database).

### Restore from R2

When the local copies are lost, and once to check the key. On the PC, in a folder that is **not**
synchronised to a cloud: the files contain household data and the key opens all copies.

Install `age` once, in PowerShell. Newer versions can decrypt the keys made in part 2:

```powershell
winget install FiloSottile.age
```

Then open a new Git Bash and create the folder:

```bash
mkdir -p /c/restore && cd /c/restore
```

1. In the browser: Cloudflare → R2 → `heimserver-backups` → `<source>/daily` → the newest
   `….tar.gz.age` → **Download**. Move it to `C:\restore`. Cloudflare puts the folders in front of the
   name, for example `mosquitto_daily_mosquitto-<time>-nightly.tar.gz.age`; `<name>` below is the name
   without `.tar.gz.age`, as `ls` shows it.
2. Write the key from the password manager into a file, not with Notepad: run the command, paste the
   note with **Shift+Insert** or a right click (Ctrl+V does not work in Git Bash), press Enter and then
   Ctrl+D.

   ```bash
   cat > key.txt
   ```

   This must print `1`:

   ```bash
   grep -c AGE-SECRET-KEY key.txt
   ```

3. Decrypt the copy, with its name instead of `<name>`, and delete the key:

   ```bash
   age -d -i key.txt -o <name>.tar.gz <name>.tar.gz.age && rm key.txt
   ```

4. Show the files in it. If this works, the key fits:

   ```bash
   tar -tzf <name>.tar.gz
   ```

   Only checking the key? Then delete the folder now with `rm -r /c/restore` and stop here.

5. Copy it to the server, with your user and the server's address:

   ```bash
   scp <name>.tar.gz <user>@<server>:~/
   ```

6. On the server, in `~/heimserver`, continue with `~/<name>.tar.gz` in place of `<backup>.tar.gz`:
   for Mosquitto and Home Assistant as [above](#restore), for `pv-insight` with
   [its steps](#restore-the-database).
7. Delete the copies on the PC (`rm -r /c/restore`) and on the server (`rm ~/<name>.tar.gz`).

## Projects

Each project lives in its own repo and docks on as a device, as a service in this stack or with its
own stack ([ADR-0006](../docs/adr/0006-how-projects-dock-on.md)).

To add a project:

1. Pick the way and add the project to the diagram and the table in the [README](../README.md).
2. If it uses MQTT: [add a user](#add-a-new-mqtt-user) with its own ACL block.
3. If it needs a host port: pick a free one and add it to the list below.

| Host port | Used by | Reachable from |
| --- | --- | --- |
| 80 | `topstack` (web) | mini PC only |
| 1883 | Mosquitto | home network |
| 3001 | `topstack` (Uptime Kuma) | mini PC only |
| 8080 | `arkraider` (health, planned) | mini PC only |
| 8081 | `topstack` beta (web) | mini PC only |
| 8123 | Home Assistant | home network |

### AquaPilot (plant watering, device `ap1`)

| File here | Copied from (repo `aquapilot`) |
| --- | --- |
| `homeassistant/packages/aquapilot.yaml` | `infra/ha/packages/aquapilot.yaml` |
| `homeassistant/dashboards/aquapilot.yaml` | `infra/ha/dashboards/aquapilot.yaml` |

Copied unchanged from aquapilot commit `8b5cec6`. **Do not edit them here** – change them in
aquapilot and copy again. On the PC (Git Bash, both repos next to each other in `C:\dev`):

```bash
cp ../aquapilot/infra/ha/packages/aquapilot.yaml infra/homeassistant/packages/
cp ../aquapilot/infra/ha/dashboards/aquapilot.yaml infra/homeassistant/dashboards/
```

Update the commit hash above in the same commit.

The device creates all its entities itself via MQTT discovery (aquapilot `docs/schnittstellen.md`).
The package only adds the push notifications (tank empty, leak, sensor fault, emergency stop,
offline). After the first start, enter the notify service name without `notify.` (e.g.
`mobile_app_peters_handy`) in *Settings → Helpers → AquaPilot Meldedienst*.
Acceptance test cases: aquapilot `docs/phase1/README.md`.

### TopStack

Runs in its own Compose stack (`~/topstack`, plus `~/topstack-beta` for staging) and updates itself;
nothing of it is configured here. Its hardware controller will use this broker later. It then gets
its own users and ACL entries for `topstack/v1/#`.

### ArkRaider (planned)

Runs in its own Compose stack. It will publish system alerts to `arkraider/ops/<severity>` on this
broker, and Home Assistant forwards them. It needs an MQTT user, ACL entries and a Home Assistant
package here first (its ADR-0004).

### pv-insight

Runs as two services in this stack: the logger `pv-insight` and its database `pv-insight-db`. The
version of the logger is set in `docker-compose.yml`. A Home Assistant package follows later.

#### First start

On the server, in `~/heimserver`. Mosquitto and Home Assistant keep running. The image must be public
on GHCR (repo `pv-insight`, README, *Release*).

1. Get the new version and create the settings file:

   ```bash
   git pull
   ```

   ```bash
   cp -n .env.pv-insight.example .env.pv-insight && chmod 600 .env.pv-insight
   ```

   Make a password for the database:

   ```bash
   openssl rand -hex 24
   ```

2. Only for the alert: at healthchecks.io, create a check with period 5 minutes and grace time
   10 minutes.

3. Fill in the file with `nano .env.pv-insight`. These settings only exist on the server:

   | Setting | Value |
   | --- | --- |
   | `INVERTER_HOST` | Address of the inverter in the home network |
   | `POSTGRES_PASSWORD` | The password from step 1 |
   | `HEARTBEAT_URL` | Ping URL of the check; can stay empty |

4. Check the connection to the inverter. This reads all values once and stores nothing:

   ```bash
   docker compose -f infra/docker-compose.yml run --rm --no-deps pv-insight probe --host <address of the inverter>
   ```

5. Start the logger; its database starts with it:

   ```bash
   docker compose -f infra/docker-compose.yml up -d pv-insight
   ```

   The log must show `Logger started` and no warning:

   ```bash
   docker compose -f infra/docker-compose.yml logs pv-insight
   ```

   After a minute there must be at least two rows:

   ```bash
   docker compose -f infra/docker-compose.yml exec pv-insight-db psql -U pv_insight -c "SELECT count(*), max(time) FROM measurements"
   ```

6. Include the database in the backup. If the backup is not set up yet, do
   [part 1](#set-up-part-1-local-copies) now, including the alerts. Otherwise build it again and try it:

   ```bash
   infra/ops/install-backup.sh
   ```

   ```bash
   infra/ops/backup.sh backup manual && infra/ops/backup.sh restore-test
   ```

7. Check that the gateway of the inverter's installer still works as before, and that the check at
   healthchecks.io is "up". Test the alert once: stop the logger with
   `docker compose -f infra/docker-compose.yml stop pv-insight`, wait 15 minutes for the message and
   start it again with `up -d pv-insight`.

#### Update

A new version reaches the server through a commit that changes `docker-compose.yml`. Save the database
first, because a new version can change the tables:

```bash
infra/ops/backup.sh backup manual
```

```bash
git pull
```

```bash
docker compose -f infra/docker-compose.yml up -d pv-insight
```

Only if the version of `timescale/timescaledb` has changed, update the extension as well and make a new
backup. Older backups can only be restored with the version they come from:

```bash
docker compose -f infra/docker-compose.yml exec pv-insight-db psql -X -U pv_insight -c "ALTER EXTENSION timescaledb UPDATE"
```

#### Restore the database

Unpack the backup and copy the dump into the database container. `timescaledb-version` must be the
version that is running:

```bash
mkdir /tmp/pv && tar -C /tmp/pv -xzf <backup>.tar.gz && cat /tmp/pv/timescaledb-version
docker compose -f infra/docker-compose.yml cp /tmp/pv/pv_insight.dump pv-insight-db:/tmp/pv_insight.dump
```

Open a shell in the container:

```bash
docker compose -f infra/docker-compose.yml exec pv-insight-db bash
```

Restore into a second database, in this shell:

```bash
createdb -U pv_insight pv_insight_restored
psql -U pv_insight -d pv_insight_restored -c "CREATE EXTENSION IF NOT EXISTS timescaledb"
psql -U pv_insight -d pv_insight_restored -c "SELECT timescaledb_pre_restore()"
pg_restore -U pv_insight -d pv_insight_restored --exit-on-error /tmp/pv_insight.dump
psql -U pv_insight -d pv_insight_restored -c "SELECT timescaledb_post_restore()"
psql -U pv_insight -d pv_insight_restored -c "SELECT count(*), min(time), max(time) FROM measurements"
```

To only test the backup, delete the second database again, still in this shell:

```bash
dropdb -U pv_insight pv_insight_restored
```

In both cases, leave the shell of the container:

```bash
exit
```

If the last numbers look right, let the restored database take the place of the old one. No other
program may be connected to the old one, otherwise the renaming fails. Rows stored after the backup are
then only in `pv_insight_old`:

```bash
docker compose -f infra/docker-compose.yml stop pv-insight
docker compose -f infra/docker-compose.yml exec pv-insight-db psql -U pv_insight -d postgres -c "ALTER DATABASE pv_insight RENAME TO pv_insight_old"
docker compose -f infra/docker-compose.yml exec pv-insight-db psql -U pv_insight -d postgres -c "ALTER DATABASE pv_insight_restored RENAME TO pv_insight"
docker compose -f infra/docker-compose.yml start pv-insight
```

Delete `/tmp/pv` on the server and `/tmp/pv_insight.dump` in the container afterwards; they contain
household data. More about these steps: `docs/backup.md` in the repo `pv-insight`.
