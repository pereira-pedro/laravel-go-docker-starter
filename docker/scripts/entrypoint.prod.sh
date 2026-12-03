#!/usr/bin/env bash
# Production entrypoint: validates the mounted secrets, then runs the command.
#
# The secrets are NOT loaded into the environment here. The application reads the
# files named by the *_FILE variables itself (see services/credentials.go and
# bootstrap/runtime.go), so credentials never appear in the environment of any process.
set -euo pipefail
SCRIPT_NAME=entrypoint
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FATAL_MARKER=/tmp/supervisor-fatal

failed=0

for name in APP_KEY_FILE DATABASE_PASSWORD_FILE REDIS_PASSWORD_FILE; do
    if [ -z "${!name:-}" ]; then
        log "ERROR: $name is not set"
        failed=1
    fi
done

# Every variable that points into /run/secrets must reference a readable, non-empty file.
# Only names and paths are logged, never contents.
while IFS='=' read -r name path; do
    case "$name" in *_FILE) ;; *) continue ;; esac
    case "$path" in /run/secrets/*) ;; *) continue ;; esac
    if [ ! -r "$path" ]; then
        log "ERROR: $name points to '$path', which is missing or not readable"
        failed=1
    elif [ ! -s "$path" ]; then
        log "ERROR: $name points to '$path', which is empty"
        failed=1
    fi
done < <(env)

if [ "$failed" -ne 0 ]; then
    die "required secrets are missing: run make secrets on the host and restart" 78
fi

# Supervisor runs as a child so the container can report why it stopped: the exit-on-fatal
# listener leaves a marker when a program kept failing, and then the exit code is 1 (not the
# 0 of a clean Supervisor shutdown). SIGTERM from `docker stop` is forwarded, so both
# programs still shut down gracefully and the exit code stays 0.
if [ "${1:-}" = "supervisord" ]; then
    rm -f "$FATAL_MARKER"
    "$@" &
    child=$!
    trap 'kill -TERM "$child" 2>/dev/null || true' TERM INT

    status=0
    wait "$child" || status=$?
    # wait returns early when a trapped signal arrives: wait again for the real exit status.
    if kill -0 "$child" 2>/dev/null; then
        status=0
        wait "$child" || status=$?
    fi

    if [ -e "$FATAL_MARKER" ]; then
        log "ERROR: a supervised program kept failing; exiting so the restart policy takes over"
        exit 1
    fi
    exit "$status"
fi

exec "$@"
