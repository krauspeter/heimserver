# 0002 – Mosquitto and Home Assistant in the Compose stack

- **Status:** proposed
- **Date:** 2026-12-04

## Context

The home server needs an MQTT broker and Home Assistant: first for AquaPilot (automatic plant
watering, separate repo `aquapilot`, its ADR-0004), later for other devices and the family
notifications. AquaPilot ships a Home Assistant package (notifications) and a YAML dashboard;
the device creates its entities itself via MQTT discovery.

Questions: how does the HA configuration get onto the server, and how do files from other repos
(AquaPilot) get in?

## Options

**HA configuration**

1. Whole HA `/config` folder in git – everything versioned, but HA writes runtime state
   (`.storage`, database, logs) into the same folder, so it needs a long `.gitignore` and the
   working tree on the server is always dirty.
2. Runtime folder outside git (`data/homeassistant`), and only `configuration.yaml`, `packages/`
   and `dashboards/` mounted read-only from the repo – clean split, deploy is `git pull`; things
   created in the UI stay in the runtime folder.

**Files from AquaPilot**

1. Copy into this repo with a note where they came from (source path and commit).
2. Sync script that pulls them from the aquapilot repo during deploy – always current, but the
   server needs the second repo and the deployed state is not visible in this repo's history.

## Decision

HA option 2 and AquaPilot option 1. The server only needs this repo, every change to the running
configuration is a reviewed commit here, and the copied files are small and change rarely.

MQTT: Mosquitto 2 without anonymous access, one user per client, an ACL per user. The broker
connection of HA is set up in the UI (HA no longer supports it in YAML).

## Consequences

- Copied files must not be edited here; a change goes through aquapilot and is copied again
  (`infra/README.md` has the command).
- Secrets (MQTT passwords) live only on the server and in the HA UI.
- Image tags `eclipse-mosquitto:2` and `home-assistant:stable` follow updates on `pull`; pinning
  exact versions (with Dependabot for Docker) is open.
- Automations created in the HA UI are not enabled yet (needs `automations.yaml` in the runtime
  folder).
