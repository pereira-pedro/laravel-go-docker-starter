#!/usr/bin/env bash
# Idempotent project bootstrap. Runs inside the development container (cwd: /app).
#
#   bootstrap.sh [--migrate]
#
#   1. Detects an existing Laravel Go application.
#   2. Otherwise creates one with `laravel new --go` in a temporary directory and
#      merges it into the project without overwriting any existing file.
#   3. Installs Go and frontend dependencies from go.sum and package-lock.json.
#   4. Creates .env when missing and an APP_KEY only when none exists.
#   5. Waits for PostgreSQL and Redis, and optionally runs the migrations.
#   6. Fixes permissions (never chmod 777).
#
# It is safe to run any number of times and never recreates the application.
set -euo pipefail
SCRIPT_NAME=bootstrap
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROJECT_DIR="${PROJECT_DIR:-/app}"
NEW_APP_NAME="${LARAVEL_APP_NAME:-app}"
WAIT_TIMEOUT="${BOOTSTRAP_WAIT_TIMEOUT:-90}"
RUN_MIGRATIONS=false

for arg in "$@"; do
    case "$arg" in
        --migrate) RUN_MIGRATIONS=true ;;
        -h | --help) sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown option: $arg" ;;
    esac
done

cd "$PROJECT_DIR"

application_exists() { [ -f go.mod ] && [ -f main.go ] && [ -f bootstrap/app.go ]; }

# Appends the lines of $2 that are missing from $1 (used for .gitignore).
append_missing_lines() {
    local target="$1" source="$2" line added=0
    while IFS= read -r line || [ -n "$line" ]; do
        [ -z "$line" ] && continue
        if ! grep -qxF -- "$line" "$target"; then
            if [ "$added" -eq 0 ]; then printf '\n# Laravel Go\n' >> "$target"; fi
            printf '%s\n' "$line" >> "$target"
            added=$((added + 1))
        fi
    done < "$source"
    [ "$added" -eq 0 ] || log "merged $added entries into $target"
}

# Appends the variables of $2 whose names are missing from $1 (used for .env.example).
append_missing_variables() {
    local target="$1" source="$2" line name added=0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in [A-Z_]*=*) ;; *) continue ;; esac
        name="${line%%=*}"
        if ! grep -q "^${name}=" "$target" && ! grep -q "^# *${name}=" "$target"; then
            if [ "$added" -eq 0 ]; then printf '\n# Added by the Laravel Go skeleton\n' >> "$target"; fi
            printf '%s\n' "$line" >> "$target"
            added=$((added + 1))
        fi
    done < "$source"
    [ "$added" -eq 0 ] || log "added $added new variables to $target"
}

create_application() {
    local tmp source
    tmp="$(mktemp -d /tmp/laravel-new.XXXXXX)"
    trap 'rm -rf "$tmp"' EXIT

    log "no application found: creating one with 'laravel new --go' (this downloads dependencies)"
    (cd "$tmp" && laravel new "$NEW_APP_NAME" --go)
    source="$tmp/$NEW_APP_NAME"

    # Existing files win. node_modules and the compiled binary are rebuilt inside the
    # project, and .env is created later from .env.example.
    rsync -a --ignore-existing \
        --exclude '/node_modules' --exclude '/app' --exclude '/.env' --exclude '/.git' \
        "$source"/ "$PROJECT_DIR"/

    local kept=()
    local relative
    while IFS= read -r relative; do
        # .gitignore is merged above, not kept as is.
        [ "$relative" = ".gitignore" ] && continue
        if [ -e "$relative" ] && ! cmp -s "$source/$relative" "$relative"; then
            kept+=("$relative")
        fi
    done < <(cd "$source" && find . -type f -not -path './node_modules/*' -not -path './.git/*' -not -name app -not -name .env | sed 's|^\./||')

    [ ! -f "$source/.gitignore" ] || append_missing_lines .gitignore "$source/.gitignore"
    [ ! -f "$source/.env.example" ] || append_missing_variables .env.example "$source/.env.example"

    if [ "${#kept[@]}" -gt 0 ]; then
        log "kept existing files that differ from the skeleton: ${kept[*]}"
    fi
    trap - EXIT
    rm -rf "$tmp"
}

install_dependencies() {
    log "downloading Go modules"
    go mod download
    ensure_node_modules
}

# The first `laravel dev` compiles Air (the Go hot-reload tool) and downloads its
# dependencies. Do it now, once, so the first start is not mistaken for a hang.
warm_up_air() {
    local version
    version="$(grep -o 'air-verse/air@v[0-9][0-9.]*' package.json | head -n 1 || true)"
    [ -n "$version" ] || return 0
    log "warming up the Go build cache (${version})"
    GOBIN=/tmp/air-warmup go install "github.com/${version}" > /dev/null 2>&1 || log "warm-up skipped (not required)"
    rm -rf /tmp/air-warmup
}

ensure_environment_file() {
    if [ ! -f .env ]; then
        [ -f .env.example ] || die ".env.example is missing"
        cp .env.example .env
        log "created .env from .env.example"
    fi
    chmod 600 .env

    # key:generate refuses to replace an existing key, and we do not even try to.
    if grep -Eq '^APP_KEY=.+' .env; then
        log "APP_KEY already set: leaving it untouched"
    else
        log "generating APP_KEY"
        laravel key:generate
    fi
}

wait_for_services() {
    if [ -n "${DATABASE_URL:-}" ]; then
        log "waiting for PostgreSQL ($(url_host "$DATABASE_URL"):$(url_port "$DATABASE_URL" 5432))"
        wait_for_tcp "$(url_host "$DATABASE_URL")" "$(url_port "$DATABASE_URL" 5432)" "$WAIT_TIMEOUT"
    fi
    if [ -n "${REDIS_URL:-}" ]; then
        log "waiting for Redis ($(url_host "$REDIS_URL"):$(url_port "$REDIS_URL" 6379))"
        wait_for_tcp "$(url_host "$REDIS_URL")" "$(url_port "$REDIS_URL" 6379)" "$WAIT_TIMEOUT"
    fi
}

fix_permissions() {
    mkdir -p storage/app/private storage/app/public storage/framework/sessions storage/logs
    # Owner read/write, group/others read-only: never world-writable.
    chmod -R u+rwX,go+rX,go-w storage
    if [ -d docker/scripts ]; then
        find docker/scripts -name '*.sh' -exec chmod 755 {} +
    fi
    return 0
}

if application_exists; then
    log "application already present: not recreating it"
else
    create_application
fi

install_dependencies
ensure_environment_file
warm_up_air
wait_for_services

if [ "$RUN_MIGRATIONS" = true ]; then
    bash "$(dirname "${BASH_SOURCE[0]}")/migrate.sh" dev
fi

fix_permissions
log "done. Start the stack with: make dev"
