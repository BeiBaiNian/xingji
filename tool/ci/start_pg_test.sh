#!/usr/bin/env bash
# Starts the isolated PostgreSQL 16 instance used by the integration tests:
# TLS on, port 55473, trust authentication, schema 001..003 and test roles.
# Writes the test CA to $RUNNER_TEMP/xingji-test-ca.pem (or ./xingji-test-ca.pem).
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
ca_out="${RUNNER_TEMP:-$PWD}/xingji-test-ca.pem"
name=xingji-pg-test

# CA plus a server certificate whose only SAN is DNS:localhost. The TLS test
# expects 127.0.0.1 (no matching SAN) and an untrusted chain to be rejected.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=XingJi Test CA" \
  -keyout "$work/ca.key" -out "$work/ca.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" \
  -keyout "$work/server.key" -out "$work/server.csr" 2>/dev/null
printf 'subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n' > "$work/ext.cnf"
openssl x509 -req -in "$work/server.csr" -CA "$work/ca.crt" -CAkey "$work/ca.key" \
  -CAcreateserial -days 2 -extfile "$work/ext.cnf" -out "$work/server.crt" 2>/dev/null
cp "$work/ca.crt" "$ca_out"

docker rm -f "$name" >/dev/null 2>&1 || true
# PostgreSQL insists on a private key it owns, so copy it inside the container.
docker run -d --name "$name" -p 55473:5432 \
  -e POSTGRES_HOST_AUTH_METHOD=trust \
  -v "$work:/certs:ro" postgres:16 bash -c '
    cp /certs/server.crt /certs/server.key /tmp/ &&
    chown postgres:postgres /tmp/server.crt /tmp/server.key &&
    chmod 600 /tmp/server.key &&
    exec docker-entrypoint.sh postgres -c ssl=on \
      -c ssl_cert_file=/tmp/server.crt -c ssl_key_file=/tmp/server.key' >/dev/null

# The image restarts the server once after initialisation, so require a
# successful query on the final instance twice in a row.
ok=0
for _ in $(seq 1 60); do
  if docker exec "$name" psql -U postgres -d postgres -Atc 'SELECT 1' >/dev/null 2>&1; then
    ok=$((ok + 1)); [ "$ok" -ge 2 ] && break
  else
    ok=0
  fi
  sleep 1
done
[ "$ok" -ge 2 ] || { docker logs "$name"; echo "PostgreSQL did not become ready" >&2; exit 1; }

psql_file() {
  docker exec -i "$name" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q < "$1"
}
psql_file "$root/database/001_init.sql"
psql_file "$root/database/002_permanent_delete.sql"
psql_file "$root/database/003_changes_compaction.sql"
# The upgrade scripts are documented as repeatable; prove it on every run.
psql_file "$root/database/002_permanent_delete.sql"
psql_file "$root/database/003_changes_compaction.sql"
psql_file "$root/tool/ci/pg_test_setup.sql"

version="$(docker exec "$name" psql -U postgres -d postgres -Atc 'SELECT xingji.api_version()')"
[ "$version" = "2" ] || { echo "unexpected api_version: $version" >&2; exit 1; }
echo "PostgreSQL ready on 55473, CA at $ca_out"
