# heimserver

> The platform for Peter's home projects: one mini PC, shared services, Docker Compose.

[![CI](https://github.com/krauspeter/heimserver/actions/workflows/ci.yml/badge.svg)](https://github.com/krauspeter/heimserver/actions/workflows/ci.yml)
![License](https://img.shields.io/badge/license-MIT-green)

This repo holds what all projects share: the MQTT broker, Home Assistant and the way changes get onto
the server. The projects themselves live in their own repos and dock on here.

## Architecture

```
 devices                EQ14 mini PC (Debian, Docker)                     outside

                  ┌─ shared stack (this repo) ─────────────┐
 aquapilot ─MQTT─►│ Mosquitto ◄────► Home Assistant ───────┼──► companion app
                  │     ▲ MQTT *                           │    (notifications)
 PV inverter ─────┼► pv-insight                            │
                  └─────▲──────────────────────────────────┘
                        │ MQTT (system alerts) *
                  ┌─ own stacks (own repos) ───────────────┐
                  │ arkraider *  ──────────────────────────┼──► Telegram
                  │ topstack     ──────────────────────────┼──► Cloudflare Tunnel
                  └────────────────────────────────────────┘
                                                  * planned
```

A project docks on in one of three ways ([ADR 0006](docs/adr/0006-how-projects-dock-on.md)):

1. **Device** in the home network: own hardware that only speaks MQTT.
2. **Service in the shared stack:** closely tied to the broker and Home Assistant.
3. **Own stack** on the same mini PC: own releases and data, keeps running without the shared stack.

The services of the shared stack are only reachable in the home network; remote access via Tailscale
is planned.

## Projects on this server

| Project | What it does | Docks on as | Status |
| --- | --- | --- | --- |
| [`aquapilot`](https://github.com/krauspeter/aquapilot) | Automatic plant watering (embedded) | Device; Home Assistant package and dashboard | Configuration loaded, device not connected yet |
| [`pv-insight`](https://github.com/krauspeter/pv-insight) | PV data logger, dashboards, forecast | Service in the shared stack | Logger built in, not started on the server yet |
| [`topstack`](https://github.com/krauspeter/topstack) | Life tracker and tournaments for a Magic group | Own stack; MQTT later, with its hardware controller | In production |
| [`arkraider`](https://github.com/krauspeter/arkraider) | Stock and price monitor for gaming hardware | Own stack; system alerts via MQTT | Planned |

## Features

| Feature | Status |
| --- | --- |
| Compose stack with Mosquitto and Home Assistant | ✅ running since 2026-12-13 |
| AquaPilot package and dashboard | 🚧 loaded, the device is not connected yet |
| `pv-insight` logger and database | 🚧 built, not started on the server yet |
| Waste collection and weather reminders as a Home Assistant package | ⏳ planned |
| Nightly backup of Mosquitto, Home Assistant and the `pv-insight` database | 🚧 built, not set up on the server yet |
| Remote access via Tailscale | ⏳ planned |

## Deploy

The server has a clone of this repo. A change goes live with `git pull` and a restart of the affected
service. First start, MQTT users and all commands: [`infra/README.md`](infra/README.md).

## Security

- SSH with keys only.
- Every MQTT client has its own user and an ACL; there is no anonymous access.
- No secrets in the repo: passwords only live on the server and in the Home Assistant UI.
- No ports are forwarded to the internet. TopStack is public through its own Cloudflare Tunnel; the
  services of this stack are only reachable in the home network.

## Operations

- **Updates:** Debian security updates run automatically (`unattended-upgrades`). A concept for the
  container images is planned.
- **Backups:** built, set-up on the server pending: every night, local and encrypted in Cloudflare R2
  ([ADR 0007](docs/adr/0007-backups.md)), set up with [`infra/README.md`](infra/README.md#backups);
  TopStack has its own.
- **Power consumption:** measurement planned.

## Decisions

- [0001 – One monorepo for the whole system](docs/adr/0001-monorepo.md) (superseded by 0003)
- [0002 – Mosquitto and Home Assistant in the Compose stack](docs/adr/0002-mosquitto-home-assistant.md) (proposed)
- [0003 – Projects live in their own repos](docs/adr/0003-projects-in-own-repos.md)
- [0004 – Debian 13 without a desktop as the server OS](docs/adr/0004-debian-13.md)
- [0005 – One MQTT broker for all projects](docs/adr/0005-one-mqtt-broker.md)
- [0006 – Three ways for a project to dock on](docs/adr/0006-how-projects-dock-on.md)
- [0007 – One nightly backup for everything outside TopStack](docs/adr/0007-backups.md)

## License

[MIT](LICENSE)
