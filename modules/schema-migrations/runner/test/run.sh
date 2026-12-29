#!/bin/sh
# Runner tests: the runner image against PostgreSQL 17, with S3 stubbed by a directory
# (MIGRATE_TEST_S3_DIR) and a password instead of an IAM token (MIGRATE_TEST_PASSWORD). Both are
# refused unless MIGRATE_TEST_MODE=1, which the task definition never sets.
#
# Usage: run.sh [case ...]     (no arguments runs every case)
# Environment:
#   ENGINE   docker (default) or container (Apple's container CLI)
#   IMAGE    image under test (default: built from .. as pgaurora-migrator:test)
#   BULK     set to 0 to skip the 500-migration timing case
set -eu

here=$(cd "$(dirname "$0")" && pwd)
ENGINE=${ENGINE:-docker}
IMAGE=${IMAGE:-}
BULK=${BULK:-1}
PREFIX=smtest-$$
PG=$PREFIX-pg
work=$(mktemp -d "${TMPDIR:-/tmp}/pgaurora-runner-test.XXXXXX")
s3="$work/s3"
mkdir -p "$s3"
# Only the S3 stub is shared with the runner (uid 10001); the work directory stays private (mktemp 0700)
chmod 0777 "$s3"
passed=0
failed=0
failures=""

# s3_sh <command>: run a shell command as root in the image with the S3 stub at /s3. On Linux the files
# the runner writes belong to uid 10001, so the host user cannot change or remove them directly.
s3_sh() {
  $ENGINE run --rm -u 0 -v "$s3:/s3" --entrypoint /bin/sh "$IMAGE" -c "$1" 2>/dev/null
}

cleanup() {
  [ -n "${IMAGE_READY:-}" ] && s3_sh 'rm -rf /s3/* /s3/.[!.]*' || true
  $ENGINE rm -f "$PG" >/dev/null 2>&1 || true
  [ "$ENGINE" = docker ] && docker network rm "$PREFIX" >/dev/null 2>&1 || true
  if [ -n "${KEEP:-}" ]; then say "kept $work"; else rm -rf "$work"; fi
}
trap cleanup EXIT

say() { printf '%s\n' "$*" >&2; }

if [ -z "$IMAGE" ]; then
  IMAGE=pgaurora-migrator:test
  say "building $IMAGE"
  $ENGINE build -t "$IMAGE" "$here/.." >/dev/null
fi
IMAGE_READY=1

# ----
# PostgreSQL 17
# ----

if [ "$ENGINE" = docker ]; then
  docker network create "$PREFIX" >/dev/null
  docker run -d --name "$PG" --network "$PREFIX" -e POSTGRES_PASSWORD=postgres postgres:17-alpine >/dev/null
  DB_HOST=$PG
  NET="--network $PREFIX"
else
  container run -d --name "$PG" -e POSTGRES_PASSWORD=postgres postgres:17-alpine >/dev/null
  DB_HOST=""
  NET=""
fi

psql_admin() { # psql as postgres inside the database container
  $ENGINE exec -i "$PG" psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d app "$@"
}

i=0
until $ENGINE exec "$PG" pg_isready -U postgres >/dev/null 2>&1 && $ENGINE exec "$PG" psql -U postgres -tAc 'select 1' >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -lt 60 ] || { say "postgres did not start"; exit 1; }
  sleep 1
done
if [ -z "$DB_HOST" ]; then
  DB_HOST=$(container inspect "$PG" | jq -r '[.. | objects | .ipv4Address? // empty][0]' | cut -d/ -f1)
fi
$ENGINE exec "$PG" psql -X -q -U postgres -c 'CREATE DATABASE app' >/dev/null

reset_db() {
  psql_admin <<'SQL' >/dev/null
DROP SCHEMA IF EXISTS app CASCADE;
DROP SCHEMA IF EXISTS schema_migrations CASCADE;
DROP SCHEMA IF EXISTS schema_migrations2 CASCADE;
DROP ROLE IF EXISTS schema_migrator;
CREATE ROLE schema_migrator LOGIN PASSWORD 'migrator';
CREATE SCHEMA app AUTHORIZATION schema_migrator;
CREATE SCHEMA schema_migrations AUTHORIZATION schema_migrator;
SQL
  s3_sh 'rm -rf /s3/* && mkdir -p /s3/bundles && chmod 0777 /s3/bundles' 
}

# ----
# Bundles and runs
# ----

# bundle <name> <source dir...>: tar the files of the directories (later ones win) into the S3 stub
# with the image's GNU tar, and print the SHA-256. Records the S3 additional checksum alongside.
bundle() {
  name=$1
  shift
  src="$work/src-$name"
  rm -rf "$src"
  mkdir -p "$src"
  for d in "$@"; do cp "$d"/* "$src"/; done
  chmod -R a+rX "$src"
  $ENGINE run --rm -u 0 -v "$src:/src" -v "$s3:/s3" --entrypoint /bin/sh "$IMAGE" -c "
    mkdir -p /s3/bundles
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C /src -cf - . | gzip -n -9 > /s3/bundles/$name.tgz
    sha256sum /s3/bundles/$name.tgz | cut -d' ' -f1 > /s3/bundles/$name.tgz.sha
    cut -c1-64 /s3/bundles/$name.tgz.sha | tr a-f A-F | basenc --base16 -d | base64 | tr -d '\n' > /s3/bundles/$name.tgz.checksum
  " 2>/dev/null
  cat "$s3/bundles/$name.tgz.sha"
}

# migrate <name> <mode> <bundle> [VAR=value ...]: run the image; output in $work/<name>.out, exit code
# in $work/<name>.rc, result in $work/<name>.json
migrate() {
  name=$1 mode=$2 b=$3
  shift 3
  sha=""
  [ -n "$b" ] && sha=$(cat "$s3/bundles/$b.tgz.sha")
  set -- -e MODE="$mode" -e RUN_ID="$name" -e BUNDLE_KEY="bundles/$b.tgz" -e BUNDLE_SHA256="$sha" \
    -e DB_HOST="$DB_HOST" -e DB_PORT=5432 -e DB_NAME=app -e DB_USER=schema_migrator -e AWS_REGION=us-east-1 \
    -e HISTORY_SCHEMA=schema_migrations -e MANAGED_SCHEMAS=app -e LOCK_TIMEOUT=5s -e STATEMENT_TIMEOUT=2min \
    -e QUEUE_TIMEOUT=1min -e RUN_TIMEOUT=10min -e ALLOW_VALIDATE=true -e DESTRUCTIVE_GATE=false \
    -e OUT_OF_ORDER=false -e ARTIFACT_BUCKET=stub -e INSTANCE_NAME=test -e GIT_COMMIT=abc123 -e ACTOR=tester \
    -e MIGRATE_TEST_MODE=1 -e MIGRATE_TEST_PASSWORD=migrator -e MIGRATE_TEST_S3_DIR=/s3 -e MIGRATE_TEST_SSLMODE=disable \
    "$@"
  rc=0
  # shellcheck disable=SC2086 # NET is empty or two words
  $ENGINE run --rm --name "$PREFIX-$name" $NET -v "$s3:/s3" "$@" "$IMAGE" > "$work/$name.out" 2>&1 || rc=$?
  echo "$rc" > "$work/$name.rc"
  # The runner writes with umask 077 as uid 10001; let the host read the results (Linux)
  s3_sh 'chmod -R a+rX /s3' || true
  cp "$s3/runs/$name/result.json" "$work/$name.json" 2>/dev/null || echo '{}' > "$work/$name.json"
  return 0
}

# migrate_bg: as migrate, in the background
migrate_bg() {
  migrate "$@" &
}

rc_of() { cat "$work/$1.rc"; }
jqr() { jq -r "$2" "$work/$1.json"; }

check() { # check <description> <condition command...>
  d=$1
  shift
  if "$@"; then
    passed=$((passed + 1))
    say "  ok   $d"
  else
    failed=$((failed + 1))
    failures="$failures
  - $current: $d"
    say "  FAIL $d"
  fi
}
eq() { [ "$1" = "$2" ] || { say "       expected '$2', got '$1'"; return 1; }; }
has() { grep -q -- "$2" "$work/$1.out" || { say "       '$2' not in output of $1"; tail -20 "$work/$1.out" >&2; return 1; }; }
sql() { psql_admin -c "$1"; }

# ----
# Cases
# ----

case_config() {
  migrate cfg plan "" -e MANAGED_SCHEMAS=
  check "missing configuration exits 7" eq "$(rc_of cfg)" 7
  migrate cfg2 plan "" -e MIGRATE_TEST_MODE=0
  check "test settings are refused without MIGRATE_TEST_MODE=1" eq "$(rc_of cfg2)" 7
}

case_plan_validate_apply() {
  reset_db
  bundle basic "$here/fixtures/basic" >/dev/null
  migrate plan1 plan basic
  check "plan exits 0" eq "$(rc_of plan1)" 0
  check "plan lists 3 pending files" eq "$(jqr plan1 '.pending | length')" 3
  check "plan marks the .sql.conf file non-transactional" eq "$(jqr plan1 '[.pending[] | select(.non_transactional)] | .[0].file')" V2__add_orders_status_idx.sql
  check "plan writes a run row" eq "$(sql "select status from schema_migrations.migration_runs where run_id = 'plan1'")" ok
  check "plan prints the result line" has plan1 "MIGRATION_RESULT status=ok run=plan1 mode=plan"

  migrate val1 validate basic
  check "validate exits 0" eq "$(rc_of val1)" 0
  check "validate lists the concurrent index as not validated" eq "$(jqr val1 '.not_validated[0].file')" V2__add_orders_status_idx.sql
  check "validate leaves no change" eq "$(sql "select coalesce(to_regclass('app.orders')::text, 'absent')")" absent

  migrate apply1 apply basic
  check "apply exits 0" eq "$(rc_of apply1)" 0
  check "apply reaches version 2" eq "$(jqr apply1 .version_after)" 2
  check "apply records 3 applied files" eq "$(jqr apply1 '.applied | length')" 3
  check "the concurrent index exists" eq "$(sql "select count(*) from pg_indexes where indexname = 'orders_status_idx'")" 1
  check "placeholders are not replaced" has_default
  check "flyway history has the baseline and 3 rows" eq "$(sql 'select count(*) from schema_migrations.flyway_schema_history where success')" 4
  check "the run row has the versions" eq "$(sql "select version_before || ' ' || version_after from schema_migrations.migration_runs where run_id = 'apply1'")" "0 2"
  check "apply writes snapshots/latest.sql" test -s "$s3/snapshots/latest.sql"
  check "apply writes the per-run snapshot" test -s "$s3/snapshots/runs/apply1/schema.sql"
  check "summary.md is written" test -s "$s3/runs/apply1/summary.md"

  migrate plan2 plan basic
  check "nothing is pending after apply" eq "$(jqr plan2 '.pending | length')" 0

  # R__ re-runs after a change
  mkdir -p "$work/r-change"
  echo 'CREATE OR REPLACE VIEW orders_summary AS SELECT status, count(*) AS n, max(id) AS last_id FROM orders GROUP BY status;' \
    > "$work/r-change/R__orders_summary_view.sql"
  bundle rchange "$here/fixtures/basic" "$work/r-change" >/dev/null
  migrate plan3 plan rchange
  check "a changed R__ file is pending" eq "$(jqr plan3 '.pending[0].state')" Outdated
  migrate apply3 apply rchange
  check "the changed R__ file re-runs" eq "$(sql "select count(*) from information_schema.columns where table_name = 'orders_summary' and column_name = 'last_id'")" 1

  # Drift after a manual change
  migrate drift1 drift ""
  check "no drift right after apply" eq "$(rc_of drift1)" 0
  sql 'ALTER TABLE app.orders ADD COLUMN manual text' >/dev/null
  migrate drift2 drift ""
  check "a manual ALTER is drift (exit 6)" eq "$(rc_of drift2)" 6
  check "drift status" eq "$(jqr drift2 .status)" drift
  check "the summary shows the diff" grep -q 'manual' "$s3/runs/drift2/summary.md"
  sql 'ALTER TABLE app.orders DROP COLUMN manual' >/dev/null

  # An edited applied file fails, and repair records the change
  mkdir -p "$work/edit"
  sed 's/new/fresh/' "$here/fixtures/basic/V1__create_app_orders.sql" > "$work/edit/V1__create_app_orders.sql"
  bundle edited "$here/fixtures/basic" "$work/r-change" "$work/edit" >/dev/null
  migrate edit1 plan edited
  check "an edited applied file fails plan" eq "$(rc_of edit1)" 2
  check "the error is a validation error" eq "$(jqr edit1 .error.code)" VALIDATE_ERROR
  migrate edit2 apply edited
  check "an edited applied file fails apply" eq "$(rc_of edit2)" 2
  migrate repair1 repair edited
  check "repair exits 0" eq "$(rc_of repair1)" 0
  check "repair records the aligned checksum" eq "$(jqr repair1 '.applied[0].action + ":" + .applied[0].version')" checksum_aligned:1
  check "the run row has mode repair" eq "$(sql "select mode from schema_migrations.migration_runs where run_id = 'repair1'")" repair
  migrate edit3 plan edited
  check "plan passes after repair" eq "$(rc_of edit3)" 0
}

has_default() {
  sql "select column_default from information_schema.columns where table_name = 'orders' and column_name = 'note'" | grep -q 'not_a_placeholder'
}

case_refusals() {
  reset_db
  bundle commit "$here/fixtures/commit" >/dev/null
  migrate commit1 plan commit
  check "a file with COMMIT is refused (exit 2)" eq "$(rc_of commit1)" 2
  check "the refusal names transaction control" has commit1 "transaction control"

  bundle basic "$here/fixtures/basic" >/dev/null
  s3_sh "printf tampered >> /s3/bundles/basic.tgz"
  migrate tamper1 plan basic
  check "a tampered bundle is rejected (exit 4)" eq "$(rc_of tamper1)" 4
  check "bundle_rejected status" eq "$(jqr tamper1 .status)" bundle_rejected

  bundle basic "$here/fixtures/basic" >/dev/null
  migrate gate0 apply basic
  bundle destructive "$here/fixtures/basic" "$here/fixtures/destructive" >/dev/null
  migrate gate1 plan destructive -e DESTRUCTIVE_GATE=true
  check "plan reports the destructive statement" eq "$(jqr gate1 '.destructive[0].findings[0].pattern')" "ALTER TABLE ... DROP"
  migrate gate2 apply destructive -e DESTRUCTIVE_GATE=true
  check "destructive without a marker is blocked (exit 5)" eq "$(rc_of gate2)" 5
  check "the column is still there" eq "$(sql "select count(*) from information_schema.columns where table_name = 'orders' and column_name = 'legacy'")" 1
  migrate gate3 apply destructive -e DESTRUCTIVE_GATE=false
  check "with the gate off, it applies" eq "$(rc_of gate3)" 0

  reset_db
  bundle allowed "$here/fixtures/basic" "$here/fixtures/destructive-allowed" >/dev/null
  migrate gate4 apply allowed -e DESTRUCTIVE_GATE=true
  check "with a marker, it applies under the gate" eq "$(rc_of gate4)" 0
  check "the marker reason is recorded" eq "$(jqr gate4 '.destructive[0].allowed_reason')" "legacy column unused since v2"

  bundle badci "$here/fixtures/basic" "$here/fixtures/destructive-allowed" "$here/fixtures/bad-concurrent" >/dev/null
  migrate badci1 apply badci
  check "a failing concurrent index fails the run" eq "$(rc_of badci1)" 2
  check "it is reported non-transactional" eq "$(jqr badci1 .error.non_transactional)" true
  check "the failing file is named" eq "$(jqr badci1 .error.file)" V4__bad_concurrent_idx.sql
  check "the SQLSTATE is recorded" eq "$(jqr badci1 .error.sqlstate)" 42P01
}

case_lock() {
  reset_db
  bundle basic "$here/fixtures/basic" >/dev/null
  migrate lock0 plan basic
  # Hold the run lock from another session for 20 seconds
  $ENGINE exec "$PG" psql -U postgres -d app -c "select pg_advisory_lock(hashtext('pgaurora-migrate:app')), pg_sleep(20)" >/dev/null 2>&1 &
  holder=$!
  sleep 2
  migrate lock1 plan basic -e QUEUE_TIMEOUT=6s
  check "a run that cannot get the lock exits 3" eq "$(rc_of lock1)" 3
  check "lock_timeout status" eq "$(jqr lock1 .status)" lock_timeout
  # The lock is per database: a run with another history schema waits for it too
  sql 'CREATE SCHEMA IF NOT EXISTS schema_migrations2 AUTHORIZATION schema_migrator' >/dev/null
  migrate lock3 plan basic -e QUEUE_TIMEOUT=6s -e HISTORY_SCHEMA=schema_migrations2
  check "a run with another history schema also waits for the database lock" eq "$(rc_of lock3)" 3
  migrate lock2 plan basic -e QUEUE_TIMEOUT=1min
  check "a run that waits gets the lock once it is free" eq "$(rc_of lock2)" 0
  wait "$holder" 2>/dev/null || true
}

case_signals() {
  reset_db
  bundle slow "$here/fixtures/basic" "$here/fixtures/slow" >/dev/null

  # kill -9 of the Flyway JVM: the shell still reports
  migrate_bg kill1 apply slow
  sleep 25
  $ENGINE exec "$PREFIX-kill1" pkill -9 java >/dev/null 2>&1 || true
  wait
  check "a killed Flyway gives status failed" eq "$(jqr kill1 .status)" failed
  check "the kill is reported in the log" has kill1 "MIGRATION_RESULT status=failed run=kill1"
  psql_admin -c "select pg_terminate_backend(pid) from pg_stat_activity where query like '%pg_sleep(60)%' and pid <> pg_backend_pid()" >/dev/null

  # SIGTERM (StopTask): stop the tool, report terminated
  migrate_bg term1 apply slow
  sleep 25
  $ENGINE stop -t 60 "$PREFIX-term1" >/dev/null 2>&1 || $ENGINE kill -s TERM "$PREFIX-term1" >/dev/null 2>&1 || true
  wait
  check "SIGTERM gives status failed" eq "$(jqr term1 .status)" failed
  check "SIGTERM gives reason terminated" has term1 "MIGRATION_RESULT status=failed run=term1 mode=apply reason=terminated"
  psql_admin -c "select pg_terminate_backend(pid) from pg_stat_activity where query like '%pg_sleep(60)%' and pid <> pg_backend_pid()" >/dev/null

  # A run that never reported is swept as abandoned by the very next run, however recent
  sql "insert into schema_migrations.migration_runs (run_id, mode, status, started_at) values ('lost1', 'apply', 'running', now())" >/dev/null
  bundle basic "$here/fixtures/basic" >/dev/null
  migrate sweep1 plan basic
  check "the sweep reports the lost run" has sweep1 "MIGRATION_RESULT status=abandoned run=lost1"
  check "the lost run is marked abandoned" eq "$(sql "select status from schema_migrations.migration_runs where run_id = 'lost1'")" abandoned
}

case_bulk() {
  [ "$BULK" = 1 ] || { say "  skip bulk timing (BULK=0)"; return 0; }
  reset_db
  gen=$("$here/gen-bulk.sh" 500 20 "$work/bulk" | head -1)
  bundle bulk_applied "$gen/applied" >/dev/null
  bundle bulk_all "$gen/all" >/dev/null
  migrate bulk0 apply bulk_applied
  check "480 migrations apply" eq "$(jqr bulk0 '.applied | length')" 480
  t0=$(date +%s)
  migrate bulk1 plan bulk_all
  t1=$(date +%s)
  migrate bulk2 validate bulk_all
  t2=$(date +%s)
  check "plan of 500 with 20 pending lists 21" eq "$(jqr bulk1 '.pending | length')" 21
  check "validate of the 20 pending passes" eq "$(rc_of bulk2)" 0
  total=$((t2 - t0))
  say "  time plan $((t1 - t0))s, validate $((t2 - t1))s, total ${total}s (container start included)"
  check "plan + validate within 10 minutes" test "$total" -le 600
}

# Scanner: lexer edge cases (strings, E'' strings, comments, quoted identifiers, dollar tags, BEGIN ATOMIC,
# DELETE forms, inline meta-commands) against expected findings, with the image's busybox awk
case_scanner() {
  # shellcheck disable=SC2016 # expanded by the container's shell
  got=$($ENGINE run --rm -v "$here/fixtures/scanner:/t:ro" --entrypoint /bin/sh "$IMAGE" -c \
    'cd /t && for f in *.sql; do awk -v file="$f" -f /usr/local/lib/migrate/destructive.awk "$f"; done' 2>/dev/null)
  check "scanner findings match fixtures/scanner/expected.tsv" eq "$got" "$(cat "$here/fixtures/scanner/expected.tsv")"
}

cases=${*:-"config scanner plan_validate_apply refusals lock signals bulk"}
for c in $cases; do
  current=$c
  say "== $c"
  "case_$c"
done

say ""
say "passed $passed, failed $failed"
if [ "$failed" -gt 0 ]; then
  say "failures:$failures"
  exit 1
fi
