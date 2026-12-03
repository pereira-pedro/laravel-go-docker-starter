#!/usr/bin/env bash
# Stage a restore without attaching to the live service or mounting its volume.
set -euo pipefail

rdb=${1:-}
image=${2:?expected the configured Redis image}
project=${3:?expected the production Compose project name}
[[ -f "$rdb" && -r "$rdb" && -s "$rdb" ]] || { echo "Expected a readable, non-empty RDB file" >&2; exit 1; }

volume=$(docker volume create --label "com.docker.compose.project=$project" --label com.docker.compose.volume=redis-data)
# Docker allocates a unique anonymous volume name. Only a failed staging volume is removed.
discard_on_failure() {
    if [[ $? -ne 0 ]]; then docker volume rm "$volume" >/dev/null; fi
}
trap discard_on_failure EXIT

docker run --rm -i --network none --user redis --volume "$volume:/data" --entrypoint sh "$image" -ec '
    cd /data
    cat > dump.rdb
    redis-check-rdb dump.rdb >/dev/null || { echo "Invalid Redis snapshot" >&2; exit 1; }
    redis-server --daemonize yes --bind 127.0.0.1 --dir /data --save "" --appendonly no --logfile /tmp/redis.log
    until [ "$(redis-cli --raw ping 2>/dev/null)" = PONG ]; do
        # Redis may need time to load a large snapshot.
        pidof redis-server >/dev/null || { cat /tmp/redis.log >&2; exit 1; }
        sleep 1
    done
    test "$(redis-cli --raw config set appendonly yes)" = OK
    while :; do
        info=$(redis-cli --raw info persistence | tr -d "\r")
        if echo "$info" | grep -qx "aof_last_bgrewrite_status:err"; then exit 1; fi
        if echo "$info" | grep -qx "aof_rewrite_in_progress:0" &&
           echo "$info" | grep -Eq "^aof_rewrites:[1-9][0-9]*$" &&
           echo "$info" | grep -qx "aof_last_bgrewrite_status:ok"; then break; fi
        pidof redis-server >/dev/null || exit 1
        sleep 1
    done
    redis-cli shutdown nosave
    redis-check-aof /data/appendonlydir/appendonly.aof.manifest >/dev/null
' < "$rdb"

printf 'Verified Redis restore volume. Set this in .env.prod to select it:\nREDIS_VOLUME=%s\n' "$volume"
