#!/bin/sh
# Exercise the production entrypoint with a root-owned, disposable volume.
set -eu
image=${1:-agent-relay:test}
volume=$(docker volume create)
cleanup() {
    if [ -n "${container:-}" ]; then docker rm -f "$container" >/dev/null; fi
    docker volume rm "$volume" >/dev/null
}
trap cleanup EXIT
docker run --rm -v "$volume:/data" --entrypoint sh "$image" -c 'umask 077; touch /data/relay.sqlite3'

for name in SECRET_KEY WEBHOOK_ENCRYPTION_KEY MESSAGE_ENCRYPTION_KEY DOT_PASSWORD DUET_PASSWORD; do
    export "$name=$(openssl rand -hex 32)"
done
container=$(docker run -d --read-only --network none -v "$volume:/data" \
    -e SECRET_KEY -e WEBHOOK_ENCRYPTION_KEY -e MESSAGE_ENCRYPTION_KEY -e DOT_PASSWORD -e DUET_PASSWORD \
    -e PUBLIC_BASE_URL=https://relay.example "$image")
docker exec "$container" sh -ec '
    for i in $(seq 1 20); do
        if grep -Eq "^Uid:[[:space:]]+10001[[:space:]]" /proc/1/status && [ -s /data/relay.sqlite3 ]; then
            grep -Eq "^NoNewPrivs:[[:space:]]+1" /proc/1/status
            test "$(stat -c %u:%g:%a /data)" = 10001:10001:700
            test "$(stat -c %u:%g:%a /data/relay.sqlite3)" = 10001:10001:600
            exit 0
        fi
        sleep 1
    done
    exit 1
'
