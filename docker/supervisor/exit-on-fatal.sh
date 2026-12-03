#!/usr/bin/env bash
# Supervisor event listener for PROCESS_STATE_FATAL.
# Leaves a marker and terminates supervisord so the container exits (non-zero, see
# entrypoint.prod.sh) and Docker's restart policy takes over. SIGTERM, not SIGKILL, so the
# program that is still healthy gets to shut down gracefully.
set -u

printf 'READY\n'
while IFS= read -r header; do
    length="${header##*len:}"
    length="${length%% *}"
    IFS= read -r -N "$length" payload
    printf 'supervisor: %s: restarts exhausted, stopping the container\n' "$payload" >&2
    : > /tmp/supervisor-fatal
    kill -TERM "$(cat /tmp/supervisord.pid)"
    printf 'RESULT 2\nOK'
    printf 'READY\n'
done
