#!/usr/bin/env bash
# Development entrypoint. Prepares the bind-mounted project, then runs the command.
set -euo pipefail
SCRIPT_NAME=entrypoint
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd /app

# Only the default command needs a ready project. One-off commands such as
# bootstrap.sh, migrate.sh or a shell must work before the application exists.
if [ "${1:-}" = "laravel" ] && [ "${2:-}" = "dev" ]; then
    [ -f go.mod ] || die "no Laravel Go application found in /app. Run 'make init' first."
    ensure_node_modules
    # A stale hot file (unclean shutdown) makes pages point at a Vite server that is not running.
    rm -f public/hot
fi

exec "$@"
