#!/bin/sh
# Production Redis entrypoint. Starts redis-server with authentication taken from a Docker
# secret, without ever placing the password on a command line (which `ps` and
# `docker inspect` would show). Extra arguments (such as --maxmemory) are passed through.
set -eu

password_file="${REDIS_PASSWORD_FILE:?REDIS_PASSWORD_FILE is required}"
if [ ! -s "$password_file" ]; then
    echo "redis: secret ${password_file} is missing or empty" >&2
    exit 1
fi

# A private, in-memory include file read once at start-up. Redis config strings are
# double-quoted, so backslashes and double quotes are escaped.
umask 077
escaped="$(cat "$password_file" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
printf 'requirepass "%s"\n' "$escaped" > /tmp/redis-auth.conf

exec redis-server /usr/local/etc/redis/redis.conf --include /tmp/redis-auth.conf "$@"
