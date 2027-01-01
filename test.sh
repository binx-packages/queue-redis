#!/bin/sh
# Runs the package's tests with coverage: ./test.sh [binx test arguments]
#
# A real Redis in Docker on 127.0.0.1:26479, and a cluster of three
# masters on 15491 to 15493 (REDIS_IMAGE picks another version or Valkey);
# ./test.sh --all runs them on Redis 6.2, 7.2, 7.4, 8 and Valkey 8, one
# after the other.
set -eu
cd "$(dirname "$0")"

if [ "${1:-}" = "--all" ]; then
  shift
  for image in redis:6.2-alpine redis:7.2-alpine redis:7.4-alpine redis:8-alpine valkey/valkey:8-alpine; do
    echo "== $image"
    REDIS_IMAGE=$image ./test.sh "$@" || exit 1
  done
  exit 0
fi

image=${REDIS_IMAGE:-redis:7.4-alpine}
name=binx-queue-redis-test
docker rm -fv "$name" "$name-cluster" >/dev/null 2>&1 || true
docker run -d --name "$name" -p 127.0.0.1:26479:6379 "$image" \
  redis-server --save "" --appendonly no >/dev/null

# A cluster of three masters on 127.0.0.1:15491 to 15493.
docker run -d --name "$name-cluster" --network host "$image" sh -c '
    # Newer servers refuse a cluster bus without TLS unless told it is
    # reachable by trusted hosts only (here: 127.0.0.1).
    bus=""
    if grep -q cluster-bus-port-protected-mode "$(command -v redis-server)"; then
      bus="--cluster-bus-port-protected-mode no"
    fi
    for p in 15491 15492 15493; do
      mkdir -p /data/$p
      redis-server --bind 127.0.0.1 --port $p --cluster-enabled yes --dir /data/$p \
        --cluster-config-file nodes.conf --save "" --appendonly no --daemonize yes $bus
    done
    sleep 1
    redis-cli --cluster create 127.0.0.1:15491 127.0.0.1:15492 127.0.0.1:15493 \
      --cluster-replicas 0 --cluster-yes
    exec tail -f /dev/null' >/dev/null

# KEEP=1 leaves the servers running afterwards, to run single test files.
if [ -z "${KEEP:-}" ]; then
  trap 'docker rm -fv "$name" "$name-cluster" >/dev/null 2>&1' EXIT
fi

i=0
until docker exec "$name" redis-cli ping 2>/dev/null | grep -q PONG; do
  i=$((i + 1)); [ "$i" -gt 120 ] && { docker logs "$name"; exit 1; }
  sleep 0.5
done
i=0
until docker exec "$name-cluster" redis-cli -p 15491 cluster info 2>/dev/null | grep -q "cluster_state:ok"; do
  i=$((i + 1)); [ "$i" -gt 120 ] && { docker logs "$name-cluster"; exit 1; }
  sleep 0.5
done

binx test --coverage --min 100 --timeout 60 "$@"
