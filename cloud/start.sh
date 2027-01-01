#!/usr/bin/env bash
# Starts the full perps demo in one container.
# Cloud Run injects PORT. Postgres and Redis run in-process unless
# DATABASE_URL / REDIS_HOST point at managed services.
set -euo pipefail

PUBLIC_PORT="${PORT:-8080}"
export NODE_ENV=production
export REDIS_HOST="${REDIS_HOST:-127.0.0.1}"
export REDIS_PORT="${REDIS_PORT:-6379}"

if [ -z "${JWT_SECRET:-}" ]; then
  echo "JWT_SECRET is required" >&2
  exit 1
fi

PIDS=()
cleanup() {
  for pid in "${PIDS[@]:-}"; do
    kill "$pid" 2>/dev/null || true
  done
}
trap cleanup EXIT INT TERM

start_local_postgres() {
  local data=/var/lib/perps/pg
  mkdir -p "$data" /var/run/postgresql
  chown -R postgres:postgres "$data" /var/run/postgresql
  if [ ! -f "$data/PG_VERSION" ]; then
    su postgres -c "/usr/lib/postgresql/16/bin/initdb -D '$data' --auth=trust" >/dev/null
  fi
  su postgres -c "/usr/lib/postgresql/16/bin/pg_ctl -D '$data' -o \"-c listen_addresses=127.0.0.1 -p 5432\" -w start"
  su postgres -c "psql -d postgres -tc \"SELECT 1 FROM pg_roles WHERE rolname='perps'\" | grep -q 1" \
    || su postgres -c "psql -d postgres -c \"CREATE USER perps WITH PASSWORD 'perps' SUPERUSER;\""
  su postgres -c "psql -d postgres -tc \"SELECT 1 FROM pg_database WHERE datname='perps'\" | grep -q 1" \
    || su postgres -c "psql -d postgres -c \"CREATE DATABASE perps OWNER perps;\""
  export DATABASE_URL="postgresql://perps:perps@127.0.0.1:5432/perps"
}

if [ -z "${DATABASE_URL:-}" ]; then
  echo "DATABASE_URL unset; starting in-container Postgres (data resets when the instance scales to zero)"
  start_local_postgres
fi

if [ "${REDIS_HOST}" = "127.0.0.1" ] || [ "${REDIS_HOST}" = "localhost" ]; then
  if ! redis-cli -h 127.0.0.1 -p "$REDIS_PORT" ping >/dev/null 2>&1; then
    redis-server --bind 127.0.0.1 --port "$REDIS_PORT" --daemonize yes --appendonly no --save ""
  fi
fi

echo "Applying database migrations"
(
  cd /app/packages/db
  bunx prisma migrate deploy
)

start_svc() {
  local name="$1"
  shift
  echo "starting $name"
  "$@" &
  PIDS+=("$!")
}

# Cloud Run sets PORT for the public listener. Keep internal services off that port.
PORT=3001 start_svc api bun run /app/apps/api/src/index.ts
PORT=3000 HOSTNAME=0.0.0.0 start_svc web node /app/apps/web/apps/web/server.js
PORT=8081 start_svc ws bun run /app/apps/ws/src/index.ts
start_svc engine bun run /app/apps/engine/src/index.ts
start_svc db-worker bun run /app/apps/db-worker/src/index.ts
start_svc price-service bun run /app/apps/price-service/src/index.ts
start_svc funding-service bun run /app/apps/funding-service/src/index.ts
start_svc liquidator bun run /app/apps/liquidator/src/index.ts

for i in $(seq 1 90); do
  if curl -fsS "http://127.0.0.1:3001/health" >/dev/null; then
    break
  fi
  if [ "$i" = 90 ]; then
    echo "API did not become healthy" >&2
    exit 1
  fi
  sleep 1
done

echo "listening on :${PUBLIC_PORT}"
PORT="$PUBLIC_PORT" caddy run --config /app/cloud/Caddyfile --adapter caddyfile &
PIDS+=("$!")
wait -n
echo "a process exited; shutting down" >&2
exit 1
