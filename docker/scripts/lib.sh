#!/usr/bin/env bash
# Shared helpers for the container scripts. Source this file; do not execute it.
# shellcheck shell=bash

log() { printf '[%s] %s\n' "${SCRIPT_NAME:-script}" "$*" >&2; }

die() {
    log "ERROR: $1"
    exit "${2:-1}"
}

# host and port of a URL such as postgres://user:secret@host:5432/db?sslmode=disable
url_authority() {
    local rest="${1#*://}"
    rest="${rest#*@}"
    printf '%s' "${rest%%[/?]*}"
}
url_host() { local authority; authority="$(url_authority "$1")"; printf '%s' "${authority%%:*}"; }
url_port() {
    local authority default="${2:-}"
    authority="$(url_authority "$1")"
    case "$authority" in
        *:*) printf '%s' "${authority##*:}" ;;
        *) printf '%s' "$default" ;;
    esac
}

# wait_for_tcp HOST PORT [TIMEOUT_SECONDS]
wait_for_tcp() {
    local host="$1" port="$2" timeout="${3:-60}" waited=0
    until (exec 3<>"/dev/tcp/${host}/${port}") 2>/dev/null; do
        if [ "$waited" -ge "$timeout" ]; then
            log "timed out after ${timeout}s waiting for ${host}:${port}"
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done
}

# postgres_alive HOST PORT: the server answers an SSLRequest, so a PostgreSQL
# postmaster (not just any listener) is accepting connections.
postgres_alive() {
    local host="$1" port="$2" reply
    { exec 3<>"/dev/tcp/${host}/${port}"; } 2>/dev/null || return 1
    printf '\x00\x00\x00\x08\x04\xd2\x16\x2f' >&3
    IFS= read -r -n 1 -t 3 reply <&3 || { exec 3>&-; return 1; }
    exec 3>&-
    [ "$reply" = "S" ] || [ "$reply" = "N" ]
}

# redis_ping HOST PORT [PASSWORD_FILE]: authenticated PING over the raw protocol,
# so no redis-cli is needed and the password never appears in an argument list.
# In the protocol a literal "$" prefixes a bulk string length, hence the single quotes.
# shellcheck disable=SC2016
redis_ping() {
    local host="$1" port="$2" password_file="${3:-}" password reply
    local LC_ALL=C
    { exec 3<>"/dev/tcp/${host}/${port}"; } 2>/dev/null || return 1
    if [ -n "$password_file" ]; then
        password="$(<"$password_file")"
        printf '*2\r\n$4\r\nAUTH\r\n$%d\r\n%s\r\n' "${#password}" "$password" >&3
        IFS= read -r -t 3 reply <&3 || { exec 3>&-; return 1; }
        case "$reply" in "+OK"*) ;; *) exec 3>&-; return 1 ;; esac
    fi
    printf '*1\r\n$4\r\nPING\r\n' >&3
    IFS= read -r -t 3 reply <&3 || { exec 3>&-; return 1; }
    exec 3>&-
    case "$reply" in "+PONG"*) return 0 ;; *) return 1 ;; esac
}

# ensure_node_modules: npm ci when node_modules is empty or package-lock.json changed.
# node_modules lives in a named volume, so a stamp records the lockfile it was built from.
ensure_node_modules() {
    [ -f package-lock.json ] || return 0
    local stamp=node_modules/.lockfile.sha256 current
    current="$(sha256sum package-lock.json | cut -d' ' -f1)"
    if [ -d node_modules/.bin ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$current" ]; then
        return 0
    fi
    log "installing frontend dependencies (npm ci)"
    npm ci
    printf '%s' "$current" > "$stamp"
}
