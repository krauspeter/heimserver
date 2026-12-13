# infra – Compose stack on the home server

| Service | Image | Purpose |
| --- | --- | --- |
| `mosquitto` | `eclipse-mosquitto:2` | MQTT broker, port 1883 in the LAN, no anonymous access |
| `homeassistant` | `ghcr.io/home-assistant/home-assistant:stable` | Dashboards, push notifications, MQTT discovery |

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
└── homeassistant/              HA's /config: .storage, database, logs
```

Everything HA writes at runtime (users, integrations, history) stays in `data/homeassistant`.
The repo only contains what we want to review and version.

## Secrets (never in git, never in a chat)

| Secret | Where it lives | Who enters it |
| --- | --- | --- |
| MQTT passwords | `data/mosquitto/passwd` (hashed) | Peter, with `mosquitto_passwd` on the server |
| MQTT password for HA | HA UI (stored in `data/homeassistant/.storage`) | Peter, in the browser |
| MQTT password for a device | the device's firmware secrets (e.g. aquapilot `secrets.h`) | Peter, on the PC |
| R2 access key, healthchecks.io URLs | `.env` in the repo folder | Peter, on the server |
| Private `age` key for the backups | password manager only, **never on the server** | Peter |

## First start

Done on 2026-12-13; only needed again for a new server. On the server.

### 1. Free port 1883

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

### 2. Start the stack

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

After a change to `mosquitto/`: `docker compose -f infra/docker-compose.yml restart mosquitto`.

## Backups

Decision and retention: [ADR-0007](../docs/adr/0007-backups.md). Every night at 03:45 the container
`backup` saves Mosquitto and Home Assistant to `~/heimserver-backups` and, encrypted, to Cloudflare R2.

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
Then build the container, start the timers and save once:

```bash
infra/ops/install-backup.sh
```

```bash
infra/ops/backup.sh backup manual && infra/ops/backup.sh restore-test
```

### Set up, part 2: encrypted copies in R2

1. **Key pair**, on the PC and not on the server: `age-keygen`. The private key (`AGE-SECRET-KEY-…`)
   goes into the password manager, the public key (`age1…`) into `.env` as `BACKUP_AGE_RECIPIENT`.
2. **Cloudflare → R2:** create the bucket `heimserver-backups` with jurisdiction EU, then an API token
   with *Object Read & Write* for **this bucket only**. Endpoint and keys go into `.env`.
3. **healthchecks.io:** one check for the backup (period 1 day, grace 2 hours) and one for the restore
   test (period 1 month, grace 2 days). The ping URLs go into `.env`.
4. Set `BACKUP_OFFSITE=on`, then save and test once as in part 1.

### Restore

The copies in `~/heimserver-backups` can be used directly. A copy from R2 is first decrypted on the PC
with the private key and then copied to the server:

```bash
age -d -i key.txt -o homeassistant.tar.gz homeassistant-<time>-nightly.tar.gz.age
```

Delete `key.txt` on the PC afterwards. Then on the server, with Home Assistant as the example
(Mosquitto works the same way). The old folder is kept until everything works:

```bash
docker compose -f infra/docker-compose.yml stop homeassistant
sudo mv data/homeassistant data/homeassistant.old
sudo mkdir data/homeassistant
sudo tar -C data/homeassistant --numeric-owner -xzf <backup>.tar.gz
docker compose -f infra/docker-compose.yml up -d --force-recreate homeassistant
```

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

### pv-insight (planned)

Will run as a service in this stack: an image from GHCR with a fixed version, plus a Home Assistant
package copied here.
