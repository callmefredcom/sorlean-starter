#!/bin/sh
# Usage: ./test.sh [dbname] — proves this repository the way a deployment would run it, on a scratch database:
#   1. fetches SORlean at the release SORLEAN_VERSION names (into .sorlean/, kept between runs),
#   2. starts it on an empty database exactly as a first deployment does: schema, add-on migrations, first company,
#   3. runs every add-on's SQL tests (addons/<name>/tests/*.sql) as the API role,
#   4. starts the gateway and checks it over HTTP (tests/smoke.py).
# SORLEAN_UPGRADE_FROM=v0.4.0 ./test.sh first starts that older release with the add-ons, then this one on the same
# database: the rehearsal of an upgrade, to run whenever SORLEAN_VERSION changes.
# Needs python3 (3.10 or later), psql/createdb/dropdb and a PostgreSQL 15+ server reached through the usual PG*
# variables (PGHOST, PGPORT, PGUSER, PGPASSWORD) as a superuser. The database named is dropped and created again.
DB=${1:-sorlean_starter_test}
cd "$(dirname "$0")" || exit 1
ROOT=$(pwd); WORK="$ROOT/.sorlean"; VERSION=$(tr -d ' \n\r' < SORLEAN_VERSION)
LOG=$(mktemp); GW=""
cleanup() { [ -z "$GW" ] || kill "$GW" 2>/dev/null; rm -f "$LOG" "$LOG.run"; }
trap cleanup EXIT
fail() { echo "== FAILED: $1"; exit 1; }

command -v psql >/dev/null && command -v createdb >/dev/null || fail "psql and createdb are needed (the PostgreSQL client tools)"
psql -qAtX -d postgres -c "select 1" >/dev/null 2>"$LOG.run" || { sed 's/^/  /' "$LOG.run"; fail "cannot connect to PostgreSQL: set PGHOST, PGPORT, PGUSER and PGPASSWORD"; }
[ "$(psql -qAtX -d postgres -c "select current_setting('server_version_num')::int >= 150000 and (select rolsuper from pg_roles where rolname = current_user)")" = t ] \
  || fail "PostgreSQL 15 or later is needed, with a superuser (PGUSER)"

# SORlean at a release, with this repository's add-ons installed where a deployment has them
tree() {
  [ -f "$WORK/$1/.sorlean-version" ] || python3 tools/fetch_sorlean.py "$WORK/$1" "$1" || exit 1
  rm -rf "$WORK/$1/addons"; mkdir -p "$WORK/$1/addons"
  for a in addons/*; do [ ! -d "$a" ] || cp -R "$a" "$WORK/$1/addons/"; done
}
tree "$VERSION"
[ -z "$SORLEAN_UPGRADE_FROM" ] || tree "$SORLEAN_UPGRADE_FROM"

# the Python packages SORlean pins and those the add-ons ask for, in an environment of this repository's own
PY=${PY:-$WORK/venv/bin/python}
if [ "$PY" = "$WORK/venv/bin/python" ]; then
  WANT=$(cat "$WORK/$VERSION/requirements.txt" addons/*/requirements.txt 2>/dev/null | cksum)
  if [ ! -x "$PY" ] || [ "$(cat "$WORK/venv/.installed" 2>/dev/null)" != "$WANT" ]; then
    echo "== installing the Python packages"
    python3 -m venv "$WORK/venv" && "$PY" -m pip install -q --disable-pip-version-check -r "$WORK/$VERSION/requirements.txt" || fail "the Python packages could not be installed"
    for r in addons/*/requirements.txt; do [ ! -f "$r" ] || "$PY" -m pip install -q --disable-pip-version-check -r "$r" || fail "$r could not be installed"; done
    echo "$WANT" > "$WORK/venv/.installed"
  fi
fi

# throwaway secrets for this run, never printed
export DATABASE_URL="dbname=$DB"
export SORLEAN_GATEWAY_PASSWORD=$("$PY" -c "import secrets; print(secrets.token_hex(20))")
export SORLEAN_SECRET_KEY=$("$PY" -c "import secrets; print(secrets.token_hex(32))")
export SORLEAN_ADMIN_KEY=$("$PY" -c "import secrets; print(secrets.token_hex(24))")
export SORLEAN_COMPANY_NAME="Test Company" SORLEAN_COUNTRY=${SORLEAN_COUNTRY:-GB} SORLEAN_EMAIL_PROVIDER=console
unset SORLEAN_SEED_DEMO SORLEAN_PUBLIC_DEMO SORLEAN_ADDONS SORLEAN_AUTO_MIGRATE REDIS_URL

dropdb --if-exists "$DB" 2>/dev/null; createdb "$DB" || fail "the database $DB could not be created"
if [ -n "$SORLEAN_UPGRADE_FROM" ]; then
  echo "== first start on SORlean $SORLEAN_UPGRADE_FROM"
  "$PY" "$WORK/$SORLEAN_UPGRADE_FROM/server/bootstrap.py" prepare || fail "SORlean $SORLEAN_UPGRADE_FROM did not start with these add-ons"
  echo "== upgrade to SORlean $VERSION"
else
  echo "== first start on SORlean $VERSION"
fi
"$PY" "$WORK/$VERSION/server/bootstrap.py" prepare || fail "SORlean $VERSION did not start: a deployment of this commit would be refused the same way"
# a restart of the same commit changes nothing and must go through
"$PY" "$WORK/$VERSION/server/bootstrap.py" prepare >"$LOG.run" 2>&1 || { cat "$LOG.run"; fail "the second start was refused"; }

for f in addons/*/tests/*.sql; do
  [ -f "$f" ] || continue
  echo "== $f"
  psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" >"$LOG.run" 2>&1; status=$?
  grep -E "NOTICE:  ok|ERROR:|ASSERT|FATAL:" "$LOG.run" | sed 's/^psql:[^ ]* //'
  cat "$LOG.run" >> "$LOG"
  [ $status -eq 0 ] || fail "$f"
done

echo "== the gateway"
PORT=$("$PY" -c "import socket; s = socket.socket(); s.bind(('127.0.0.1', 0)); print(s.getsockname()[1])"); export PORT
( cd "$WORK/$VERSION" && WEB_CONCURRENCY=1 exec "$PY" server/bootstrap.py serve ) >"$LOG.run" 2>&1 &
GW=$!
i=0; until "$PY" -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:$PORT/health', timeout=2).status == 200 else 1)" 2>/dev/null; do
  i=$((i + 1)); kill -0 "$GW" 2>/dev/null || { cat "$LOG.run"; fail "the gateway stopped while starting"; }
  [ $i -lt 120 ] || { cat "$LOG.run"; fail "the gateway did not answer /health within two minutes"; }
  sleep 1
done
"$PY" tests/smoke.py "http://127.0.0.1:$PORT" || { echo "-- gateway log"; tail -n 40 "$LOG.run"; fail "tests/smoke.py"; }
kill "$GW" 2>/dev/null; wait "$GW" 2>/dev/null; GW=""

[ -n "$KEEP_DB" ] || dropdb --if-exists "$DB"
echo "== every check passed: $(grep -c 'NOTICE:  ok' "$LOG") SQL assertions, the gateway over HTTP, on SORlean $VERSION"
