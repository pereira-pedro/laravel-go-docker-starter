#!/usr/bin/env bash
# Container health check.
#
#   healthcheck.sh live    GET /up answers 200: the process is alive and serving HTTP.
#                          /up is answered by the framework before any middleware and never
#                          touches PostgreSQL or Redis, so it is a pure liveness probe.
#   healthcheck.sh ready   live + PostgreSQL and Redis are reachable. The PostgreSQL check
#                          speaks the protocol (SSLRequest) and the Redis check authenticates
#                          and sends PING, so a dead dependency makes the container unhealthy.
#
# Compose uses "ready" (it also gates traffic from proxies that honour Docker health).
# Use "live" from a supervisor or monitor that must not restart the app because a
# dependency is down.
set -euo pipefail
SCRIPT_NAME=healthcheck
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

mode="${1:-ready}"
case "$mode" in live | ready) ;; *) die "unknown mode '$mode' (expected live or ready)" ;; esac

path="${HEALTH_PATH:-/up}"
status="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:${SERVER_PORT:-8000}${path}" 2>/dev/null || true)"
[ "$status" = "200" ] || die "GET ${path} returned '${status:-no response}' (expected 200)"

[ "$mode" = "live" ] && exit 0

if [ -n "${DATABASE_URL:-}" ]; then
    postgres_alive "$(url_host "$DATABASE_URL")" "$(url_port "$DATABASE_URL" 5432)" \
        || die "PostgreSQL is not reachable"
fi
if [ -n "${REDIS_URL:-}" ]; then
    redis_ping "$(url_host "$REDIS_URL")" "$(url_port "$REDIS_URL" 6379)" "${REDIS_PASSWORD_FILE:-}" \
        || die "Redis is not reachable or rejected the credentials"
fi
