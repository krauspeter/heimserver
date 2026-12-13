# 0006 – Three ways for a project to dock on

- **Status:** accepted
- **Date:** 2026-12-13

Extends [0003](0003-projects-in-own-repos.md).

## Context

ADR 0003 says that projects deliver an image, which `infra/docker-compose.yml` uses. That does not fit
every project: TopStack already runs in its own Compose stack on the same mini PC, ArkRaider brings its
own `compose.yaml`, and AquaPilot is a device and has no container at all.

## Options

1. **Every container runs in the shared stack** – one file shows everything; but projects with their
   own releases, backups and rollback lose them, and a change here can affect all of them.
2. **Every project has its own stack** – fully independent; but small services that only make sense
   together with the broker and Home Assistant get extra overhead.
3. **Three defined ways** – each project picks the one that fits; needs a rule, so that it stays clear.

## Decision

We choose **option 3**:

| Way | When | Examples |
| --- | --- | --- |
| Device | Own hardware in the home network, speaks only MQTT | `aquapilot` |
| Service in the shared stack | Runs permanently and is closely tied to the broker and Home Assistant | `pv-insight` (planned) |
| Own stack | Own releases and data, must keep running without the shared stack | `topstack`, `arkraider` (planned) |

For all three: shared services (broker, Home Assistant) exist only once and belong to this repo. A
project that uses MQTT gets its own user and ACL entries here. Home Assistant packages are copied here.

## Consequences

- This repo does not show the deployed version of projects with their own stack; their repos do.
- Own stacks must not depend on the shared stack to start. If the broker is down, they only lose MQTT.
- Host ports must be unique on the mini PC, so a new project checks the list in `infra/README.md`.
- Still open: one shared Grafana, a shared backup target and Tailscale. ArkRaider expects them from
  this repo, and `pv-insight` plans Grafana as well.
