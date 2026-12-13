# heimserver

> The platform for Peter's home projects: one mini PC, shared services, Docker Compose.

[![CI](https://github.com/krauspeter/heimserver/actions/workflows/ci.yml/badge.svg)](https://github.com/krauspeter/heimserver/actions/workflows/ci.yml)
![License](https://img.shields.io/badge/license-MIT-green)

This repo holds what all projects share: the MQTT broker, Home Assistant and the way changes get onto
the server. The projects themselves live in their own repos and dock on here.

## Architecture

```
 home network                EQ14 mini PC (Debian, Docker)                internet / phones

                     ┌─ stack "heimserver" (this repo) ───────┐
 aquapilot ──MQTT──► │ Mosquitto ◄────► Home Assistant ───────┼──► companion app
 (embedded)          │     ▲                                  │    (notifications)
                     │     │ MQTT (planned)                   │
 PV inverter ─Modbus─┼► pv-insight (planned)                  │
                     └────────────────────────────────────────┘
                     ┌─ stack "topstack" (own repo) ──────────┐
                     │ web app, API, PostgreSQL, monitoring ──┼──► Cloudflare Tunnel
                     │ (production and beta)                  │    (topstack.win)
                     └────────────────────────────────────────┘
```

- **This stack** holds the shared services. They are only reachable in the home network; remote access
  via Tailscale is planned. `pv-insight` will run in it as a container.
- **`topstack`** runs next to it in its own Compose stack, because it has its own release channels,
  backups and rollback ([ADR 0005](docs/adr/0005-one-mqtt-broker.md)). It will use the shared broker
  once its hardware controller exists.

## Projects on this server

| Project | What it does | Connection | Status |
| --- | --- | --- | --- |
| [`aquapilot`](https://github.com/krauspeter/aquapilot) | Automatic plant watering (embedded) | MQTT, Home Assistant package and dashboard | Configuration included |
| [`topstack`](https://github.com/krauspeter/topstack) | Life tracker and tournaments for a Magic group | Own Compose stack, reached via Cloudflare Tunnel; later MQTT | In production |
| [`pv-insight`](https://github.com/krauspeter/pv-insight) | PV data logger, dashboards, forecast | Image from GHCR, MQTT, Home Assistant package | Planned |

## Features

| Feature | Status |
| --- | --- |
| Compose stack with Mosquitto and Home Assistant | ✅ running since 2026-12-13 |
| AquaPilot package and dashboard | 🚧 loaded, the device is not connected yet |
| `pv-insight` as a container | ⏳ planned |
| Waste collection and weather reminders as a Home Assistant package | ⏳ planned |
| Backups | ⏳ planned |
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
- **Backups:** planned for this stack; TopStack has its own.
- **Power consumption:** measurement planned.

## Decisions

- [0001 – One monorepo for the whole system](docs/adr/0001-monorepo.md) (superseded by 0003)
- [0002 – Mosquitto and Home Assistant in the Compose stack](docs/adr/0002-mosquitto-home-assistant.md) (proposed)
- [0003 – Projects live in their own repos](docs/adr/0003-projects-in-own-repos.md)
- [0004 – Debian 13 without a desktop as the server OS](docs/adr/0004-debian-13.md)
- [0005 – One MQTT broker for all projects](docs/adr/0005-one-mqtt-broker.md)

## License

[MIT](LICENSE)
