# 0003 – Projects live in their own repos

- **Status:** accepted
- **Date:** 2026-12-13

Supersedes [0001](0001-monorepo.md).

## Context

ADR 0001 put everything into one monorepo. Since then three things have changed:

- AquaPilot has its own repo and docks on here with a copied Home Assistant package (ADR 0002). The
  pattern works.
- The PV evaluation is to become a portfolio project of its own, with a demo mode that runs without
  this server and without an inverter.
- The family app is dropped. Home Assistant with its companion app delivers the notifications, so
  the planned FastAPI backend and the app are not needed.

## Options

1. **Keep the monorepo** – everything in one place; but the PV project cannot be shown or started on
   its own, and AquaPilot is already an exception.
2. **One repo per project, this repo as the platform** – each project has its own README, CI and
   releases; but a change across projects needs several PRs, and the overall picture needs links.

## Decision

We choose **option 2**. `heimserver` is the platform: Compose stack, Mosquitto, Home Assistant, later
backups and Tailscale. Projects live in their own repos and deliver

- container images via GHCR, pinned to a fixed version in `infra/docker-compose.yml`, and
- Home Assistant packages, which are copied into this repo.

`collector/` moved to [`pv-insight`](https://github.com/krauspeter/pv-insight) with its history.

## Consequences

- The server still needs only this repo.
- The overall picture comes from the README and links, not from one shared source tree.
- A new project version reaches the server through a commit here, so the deployed state stays visible
  in this repo's history.
- Copied files can become outdated; `infra/README.md` records where they came from.
