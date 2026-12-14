# Mosquitto: password file and retained messages. The broker replaces its database file in one step,
# so a plain copy is consistent.
# shellcheck shell=bash

collect_mosquitto() {  # collect_mosquitto <target folder>
  cp -a /data/mosquitto/. "$1/"
}

verify_mosquitto() {  # verify_mosquitto <unpacked folder>
  [ -s "$1/passwd" ] || { log "  passwd is missing or empty"; return 1; }
}
