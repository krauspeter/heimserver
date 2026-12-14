# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Project

Platform for Peter's home projects: one mini PC (Beelink EQ14, Debian 13, Docker) and one Compose
stack with Mosquitto, Home Assistant and the PV logger `pv-insight`. TopStack runs next to it in its own Compose stack (repo
`topstack`, production with real users: do not touch it from here). Projects live in their own repos (`aquapilot`, `arkraider`, `pv-insight`, `topstack`)
and dock on here (ADR 0003 and 0006). Home Assistant delivers the notifications; there is no own app or
backend. See `README.md` and `docs/adr/`.

Peter, the author, is an experienced embedded developer (C/C++) learning server operation, Python
backends and ML. Explain new concepts briefly in German, so that Peter can explain them in interviews.
Repo content (code, ADRs, README, commits) is English.

## Layout

- `infra/` – Compose stack, Mosquitto and Home Assistant configuration; start with `infra/README.md`
- `docs/adr/` – decisions

## Commands

Windows + Git Bash. The venv only holds pre-commit: `source .venv/Scripts/activate`

```bash
pre-commit run --all-files                             # yamllint
docker compose -f infra/docker-compose.yml --profile ops config -q   # validate the Compose file
```

## Rules

- Small steps. CI must stay green.
- Never commit secrets; passwords only live on the server and in the HA UI (`infra/README.md`).
- Do not edit files copied from other repos; change them there and copy again.
- No application code here: it belongs in the project's own repo.
- Commit messages: Conventional Commits (`feat:`, `fix:`, `docs:`, `ci:`, `chore:`).
