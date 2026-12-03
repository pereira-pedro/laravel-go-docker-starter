#!/usr/bin/env bash
set -euo pipefail

project=${1:?expected a Compose project name}
[[ "$project" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || { echo "Invalid project name" >&2; exit 1; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
dir="$HOME/.config/laravel-go/$project/secrets"
names=(app_key postgres_admin_password postgres_password redis_password)
for name in "${names[@]}"; do
    if [[ -e "$root/secrets/$name" ]]; then
        echo "Move existing credentials from $root/secrets to $dir before continuing. Preserve their values." >&2
        exit 1
    fi
done

umask 077
if [[ "${2:-}" != --check ]]; then mkdir -p "$dir"; fi
[[ -d "$dir" ]] || { echo "Missing $dir. Run make secrets." >&2; exit 1; }
cd "$dir"
case "$(pwd -P)/" in "$root/"*) echo "Secrets must be outside the checkout" >&2; exit 1 ;; esac

for name in "${names[@]}"; do
    if [[ -L "$name" || -e "$name" || "${2:-}" == --check ]]; then
        [[ ! -L "$name" && -f "$name" && -s "$name" ]] || {
            echo "Missing or invalid secret file: $dir/$name" >&2
            exit 1
        }
    fi
done
[[ "${2:-}" != --check ]] || exit 0

chmod 0700 .
random_hex() { od -An -N24 -tx1 /dev/urandom | tr -d ' \n'; }
random_app_key() { printf 'base64:'; head -c 32 /dev/urandom | base64 | tr -d '\n'; }

created=()
kept=()

# Publish complete files atomically, even when two installers run concurrently.
temp=$(mktemp "$dir/.new.XXXXXXXX")
trap 'rm -f "$temp"' EXIT
for name in "${names[@]}"; do
    if [[ -s "$name" ]]; then
        kept+=("$name")
        continue
    fi
    if [[ "$name" == app_key ]]; then random_app_key > "$temp"; else random_hex > "$temp"; fi
    chmod 0640 "$temp"
    if ln "$temp" "$name"; then
        created+=("$name")
    elif [[ -f "$name" && -s "$name" && ! -L "$name" ]]; then
        kept+=("$name")
    else
        exit 1
    fi
    rm -f "$temp"
    temp=$(mktemp "$dir/.new.XXXXXXXX")
done

[ "${#created[@]}" -eq 0 ] || echo "created: ${created[*]}"
[ "${#kept[@]}" -eq 0 ] || echo "kept (already present, not modified): ${kept[*]}"

cat <<EOF

Secrets directory: ${dir}
Set SECRETS_GID=$(id -g) in .env.prod so the containers can read the group-readable files.

Back up ${dir}/app_key somewhere safe and separate from the database backups: without it
encrypted data and sessions cannot be recovered. See README.md (Backup).
EOF
