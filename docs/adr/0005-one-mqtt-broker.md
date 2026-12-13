# 0005 – One MQTT broker for all projects

- **Status:** accepted
- **Date:** 2026-12-13

## Context

TopStack already runs on the mini PC in its own Compose stack. It also started a Mosquitto on port
1883, which nothing used: its hardware controller is planned for later. The stack in this repo needs
the same port, so the two cannot run side by side.

## Options

1. **One broker in this repo** – one port, one place for users and ACLs, fits ADR 0003 (shared
   services belong to the platform); but TopStack has to give up its broker first.
2. **Two brokers on different ports** – no change to TopStack; but double maintenance, and devices
   need a special port.
3. **Use TopStack's broker for everything** – nothing new to start; but Home Assistant and AquaPilot
   would depend on the updates of an unrelated app.

## Decision

We choose **option 1**. TopStack removes its broker (its ADR-0026). It keeps its own Compose stack,
because it has its own release channels, backups and rollback.

## Consequences

- The order matters: first a TopStack release without the broker, then remove the old container, then
  start this stack (`infra/README.md`).
- If this broker is down, all projects lose MQTT.
- When TopStack needs MQTT, it gets users and ACL entries here, and we decide how its API container
  reaches the broker.
