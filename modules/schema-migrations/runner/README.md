# Migration runner image

`public.ecr.aws/kbrockhoff/pgaurora-migrator`: the image the schema-migrations submodule runs as an ECS
task. [`migrate`](migrate) (POSIX sh) wraps Flyway Community, `psql` and `pg_dump`.

## Contents

| Component | Version | Notes |
|---|---|---|
| Alpine | 3.25, pinned by digest | |
| Flyway Community | 13.15.0, no-JRE tarball, SHA-256 checked | Only the PostgreSQL database plugin and `postgresql-42.7.15.jar` are kept; other plugins fail to load without their drivers |
| OpenJDK | 21 JRE headless | |
| PostgreSQL client | 17 (`psql`, `pg_dump`) | Reads servers 9.2 and later |
| AWS CLI | 2 | IAM auth token, S3 |
| jq, coreutils (`basenc`), bash, tar, gzip | | The Flyway launcher is a bash script |
| RDS CA bundle | `/etc/ssl/rds-global-bundle.pem` | `sslmode=verify-full` |

The image runs as user `10001` with a read-only root filesystem; `/tmp` is the only writable path (a task
volume). `REDGATE_DISABLE_TELEMETRY=true`.

Measured sizes (compressed, `container image list`): **163.9 MB** for `linux/arm64` and **164.7 MB** for
`linux/amd64`, within the 300 MB budget. `psql --version`, `pg_dump --version`, `flyway --version` and
`aws --version` run in both.

## Contract

The task definition sets the static environment; the workflow overrides the per-run variables.

| Variable | Set by | Meaning |
|---|---|---|
| `MODE` | run | `plan`, `validate`, `apply`, `repair` or `drift` |
| `RUN_ID`, `GIT_COMMIT`, `RUN_URL`, `ACTOR` | run | Recorded in `migration_runs` and the result |
| `BUNDLE_KEY`, `BUNDLE_SHA256` | run | `bundles/…` object and its hex SHA-256 (not needed for `drift`) |
| `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `AWS_REGION` | task | Connection; the password is an IAM token from `aws rds generate-db-auth-token` |
| `HISTORY_SCHEMA`, `MANAGED_SCHEMAS` | task | History tables; comma-separated `search_path` and `pg_dump -n` list |
| `LOCK_TIMEOUT`, `STATEMENT_TIMEOUT`, `QUEUE_TIMEOUT`, `RUN_TIMEOUT` | task | `30s`, `15min`, … |
| `ALLOW_VALIDATE`, `DESTRUCTIVE_GATE`, `OUT_OF_ORDER`, `BASELINE_VERSION` | task | Policy |
| `ARTIFACT_BUCKET`, `INSTANCE_NAME` | task | Where bundles, results and snapshots live |

Outputs: `s3://<bucket>/runs/<RUN_ID>/result.json` (`schema_version: 1`) and `summary.md`, snapshots under
`snapshots/`, one `MIGRATION_RESULT status=<s> run=<id> mode=<m>` log line, and the exit code (0 ok,
2 failed, 3 lock_timeout, 4 bundle_rejected, 5 destructive_blocked, 6 drift, 7 configuration).

Run sequence: check configuration → fetch the bundle and verify its S3 SHA-256 checksum, its hex digest and
every path in it → scan every file (transaction control and meta-commands refused, destructive statements
and `CONCURRENTLY` reported) → connect → take the run lock (`pg_try_advisory_lock` held by a `psql`
coprocess, retried every 5 s up to `QUEUE_TIMEOUT`) → create the history table on first use (a baseline at
`BASELINE_VERSION`, else 0) → sweep abandoned runs → the mode → write the result. `SIGTERM` (ECS
`StopTask`, `stopTimeout` 120 s) stops the child tool and reports `failed reason=terminated`; a watchdog
does the same at `RUN_TIMEOUT` with `reason=timeout`.

## Verified behavior

Spikes against PostgreSQL 17/18 and the test suite below confirmed:

- `flyway info -outputType=json` gives `migrations[].state/version/type/filepath` and `schemaVersion`;
  `migrate` gives `initialSchemaVersion`, `targetSchemaVersion`, `migrations[]` and
  `error{errorCode, sqlState, lineNumber, path, message}`.
- Flyway sets `search_path` to the history schema. A `beforeEachMigrate` callback sets it to
  `MANAGED_SCHEMAS`, so unqualified names land in the managed schemas.
- `afterConnect` sets `lock_timeout` and `statement_timeout` on every Flyway connection.
- `postgresql.transactional.lock=false` keeps Flyway's own lock out of the way of `CONCURRENTLY`; a file with
  a `.sql.conf` of `executeInTransaction=false` applies `CREATE INDEX CONCURRENTLY`. A failed one gives
  `FAILED_VERSIONED_MIGRATION` with its SQLSTATE.
- Flyway refuses a non-empty history schema without its history table, so the runner creates it first.
- `flyway validate -outputType=json` exits 0 even when validation fails; the runner reads
  `validationSuccessful`. An edited applied file then fails `plan` and `apply` with `VALIDATE_ERROR`, and
  `repair` reports `checksum_aligned`.
- Placeholders are left as written (`placeholderReplacement=false`).
- **Validate driver.** A driver file `\set ON_ERROR_STOP on`, `BEGIN`, `SET LOCAL …`, `\i` each pending
  file, `ROLLBACK` leaves no change, and an error exits 3 with
  `psql:<file>:<line>: ERROR:  <SQLSTATE>: <message>` (verbose errors), which the runner parses.
  `--single-transaction` with a final `ROLLBACK` warns instead, so it was not used.
- **Run lock.** A second run waits and gets the lock once the first releases it; a run that waits longer
  than `QUEUE_TIMEOUT` exits 3.

## Tests

[`test/run.sh`](test/run.sh) builds the image (or takes `IMAGE`) and runs it against `postgres:17-alpine`
with `docker` or Apple's `container` CLI (`ENGINE=container`). S3 is a directory (`MIGRATE_TEST_S3_DIR`,
with `<key>.checksum` standing in for the S3 SHA-256 checksum) and the password is fixed
(`MIGRATE_TEST_PASSWORD`). The `MIGRATE_TEST_*` settings are refused unless `MIGRATE_TEST_MODE=1`, which
the task definition never sets.

```bash
make test-runner                                    # docker
ENGINE=container modules/schema-migrations/runner/test/run.sh
modules/schema-migrations/runner/test/run.sh lock   # one case
```

Cases: configuration errors; plan, validate and apply of tables, a concurrent index and a repeatable view;
R__ changes; snapshots; drift after a manual `ALTER`; an edited applied file and repair; refused
transaction control; a tampered bundle; the destructive gate with and without a marker; a failing
concurrent index (`non_transactional: true`, SQLSTATE 42P01); the run lock; `kill -9` of the Flyway JVM;
`SIGTERM`; abandoned-run sweep; and a timing case.

**Timing** (`gen-bulk.sh 500 20`: 480 applied, 20 pending plus a changed repeatable): `plan` 3–4 s and
`validate` 3–4 s, container start included, on an Apple silicon laptop against a local PostgreSQL 17,
against a 10-minute budget. Aurora adds network latency and IAM token generation, a few seconds per run.

`compose.yaml` starts the same pair for manual runs.

## Building

[`.github/workflows/runner-image.yml`](../../../.github/workflows/runner-image.yml) builds both
architectures with buildx on release PRs, scans with Trivy, checks the size, pushes to ECR Public with
provenance and an SBOM, signs with cosign and writes the index digest into `../locals.tf`
(`image_digest`), so each module release pins its image.

`FLYWAY_URL` can point the build at a mirror; the SHA-256 is checked either way.

### One-time ECR Public setup (maintainer)

1. In `us-east-1`, create the public repository `pgaurora-migrator` under the registry alias
   `kbrockhoff` (`aws ecr-public create-repository --repository-name pgaurora-migrator`).
2. Create the GitHub OIDC role the workflow assumes, trusted for this repository's release-please branch,
   with `ecr-public:GetAuthorizationToken`, `sts:GetServiceBearerToken` and the push actions on that
   repository only.
3. Set the repository variable `ECR_PUBLIC_PUSH_ROLE_ARN` to that role. Run the Runner image workflow
   once by `workflow_dispatch`, selecting the branch `release-please--branches--main` (create it from
   `main` if release-please has not opened it yet). Only that branch pins the digest, and the role trusts
   only it. Check that `modules/schema-migrations/locals.tf` on that branch now has a real digest instead
   of `sha256:000…`. A dispatch from `main` builds, scans and pushes but never pins.
