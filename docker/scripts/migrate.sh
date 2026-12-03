#!/usr/bin/env bash
# Runs the database migrations.
#
#   migrate.sh dev  [args...]   laravel migrate           (development container)
#   migrate.sh prod [args...]   ./app migrate --force     (production image)
#
# In production this is an explicit deployment step (see `make prod-migrate`):
# the service never migrates by itself when it starts or restarts.
set -euo pipefail
SCRIPT_NAME=migrate
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

mode="${1:-}"
[ -n "$mode" ] || die "usage: migrate.sh dev|prod [args...]"
shift

if [ -n "${DATABASE_URL:-}" ]; then
    wait_for_tcp "$(url_host "$DATABASE_URL")" "$(url_port "$DATABASE_URL" 5432)" "${MIGRATE_WAIT_TIMEOUT:-60}" \
        || die "PostgreSQL is not reachable"
fi

case "$mode" in
    dev) exec laravel migrate "$@" ;;
    prod) exec "${APP_BASE_PATH:-/app}/app" migrate --force "$@" ;;
    *) die "unknown mode '$mode' (expected dev or prod)" ;;
esac
