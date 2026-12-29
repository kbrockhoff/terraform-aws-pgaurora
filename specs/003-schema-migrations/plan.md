# Architecture Plan: GitOps Database Schema Migrations

**Branch**: `003-schema-migrations` | **Date**: 2026-12-29 | **Spec**: [spec.md](./spec.md)
**Input**: Infrastructure specification from `/specs/003-schema-migrations/spec.md`

**Enriched 2026-12-29** by `/iac.enrichplan`. See [research.md](./research.md),
[architecture.md](./architecture.md), [modules.md](./modules.md) and [quickstart.md](./quickstart.md).
Findings are folded in below and marked "(enriched)".

## Summary

A new standalone submodule, `modules/schema-migrations`, plus a reusable GitHub Actions workflow in this
repository, `.github/workflows/schema-migrations.yml`. The root module does not change.

```text
app repo PR / merge
   │  (caller workflow → uses: kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@vX.Y.Z)
   ▼
GitHub OIDC ──► IAM pipeline role (trust: named repos + branches/environments)
   │  1. tar + sha256 migrations dir ──► S3 bundle bucket (SSE-KMS, versioned)
   │  2. ecs:RunTask (mode, bundle key, digest, commit, run id as env overrides)
   │  3. poll ecs:DescribeTasks, then read result.json + summary.md from S3
   ▼
ECS Fargate task (ARM64, private subnets, SG with no ingress)
   runner image = Alpine + Flyway Community engine + psql/pg_dump 17 + AWS CLI + `migrate` entrypoint
   │  verify bundle digest → IAM auth token → advisory lock → plan | validate | apply | repair | drift
   ▼
Aurora PostgreSQL writer (TLS verify-full, IAM user "schema_migrator")
   history: <history_schema>.flyway_schema_history + <history_schema>.migration_runs
```

- **Engine**: Flyway Community (Apache 2.0). Of the options researched, it alone covers the spec's
  migration model natively: versioned and repeatable scripts, a checksum-validated history,
  repair, per-script transaction opt-out, and an advisory lock. Its paid-only features
  (dry run, destructive-change rules, drift) are things the spec defines in its own terms anyway. The
  runner's entrypoint implements them with `psql` and `pg_dump`, so no paid edition is needed.
- **Runner**: one Fargate task per run, started by the pipeline. There is no standing compute. The image is
  built and published by this repository, multi-arch, and pulled through an ECR pull-through cache.
- **Migration role**: a normal root-module IAM app user (`users_config.app_users.schema_migrator`,
  `auth = "iam"`, `access = "read_write"`). The root module's setup already gives such a user CREATE on its
  schemas and default privileges, so other users get access to what it creates (FR-018, FR-019). No root
  change is needed.
- **Iceberg / S3 Tables**: none of the seven options can migrate S3 Tables Iceberg schemas in a supported
  way. The runner's run protocol (bundle, modes, result file, history in Aurora) is engine-neutral, so a
  later spec can add an Iceberg engine (PyIceberg against the S3 Tables Iceberg REST endpoint) to the same
  task. See Research.

Idle cost per instance is about USD 0.03 a month, or USD 0.13 with the failure alarm on. A 10-minute run
costs about USD 0.003 (enriched: us-east-1 Pricing API, ARM64 0.5 vCPU / 1 GB).

## Research

### Tool evaluation (versioned PostgreSQL migrations)

Sources were checked on 2026-12-29. "Free" means usable without a paid licence or a vendor login.

| Requirement (spec) | Flyway Community 13.15.0 | Liquibase Community 5.0.5 | Atlas Community 1.4.0 | pgschema 2.1.0 | Bytebase 3.26.0 |
|---|---|---|---|---|---|
| Licence | Apache 2.0 engine | FSL-1.1 (Apache 2.0 after 2 years); not OSI | Apache 2.0 (community binary) | Apache 2.0 | MIT, plus enterprise-licensed parts |
| Versioned scripts (FR-005) | Yes, `V<ver>__<desc>.sql` | Yes (changesets; formatted SQL) | Yes, `<ver>_<name>.sql` + `atlas.sum` | **No**: declarative only, no history table | Yes, via its server |
| Repeatable scripts (FR-005) | Yes, `R__` | Yes, `runOnChange` | **No** | n/a (desired state) | Partial |
| Refuse edited applied (FR-007) | Yes, `validateOnMigrate` | Yes | Partial: re-hashed edits to fully applied files pass | No | Yes |
| Repair (FR-007) | Yes, `repair` | Yes, `clear-checksums` / `changelog-sync` | Yes, `migrate set` | n/a | Yes |
| Per-script transaction + opt-out (FR-008) | Yes, `executeInTransaction` per-script `.conf` | Yes, `runInTransaction:false` | Yes, `-- atlas:txmode none` | Automatic | Yes |
| Single-run lock (FR-013) | Yes, PostgreSQL lock | Lock table (stale locks need `release-locks`) | Yes, advisory lock | Fingerprint check only | Server-side |
| Dry run / plan (FR-015) | `info` free; dry run **paid** | `update-sql` free | `--dry-run` free | Yes (`plan`) | Yes |
| Destructive detection (FR-016) | **Enterprise** | **Secure** (paid) | Lint is Pro in the default binary, unclear in Community | None | Free SQL review |
| Drift (FR-028) | **Enterprise** | Basic `diff` free; drift reports paid | `schema diff` free; monitoring paid | Yes (`plan` vs live) | Yes |
| IAM token auth | Token as password (entrypoint) | Token as password (entrypoint) | Native `aws_rds_token` | Token as `PGPASSWORD` | Native (incl. cross-account) |
| Official image, arm64 | `flyway/flyway`, ~400 MB, JRE 25 | `liquibase/liquibase`, ~125 MB, JRE 21 | `arigaio/atlas`, ~14 MB (community) | `pgplex/pgschema`, ~10 MB | `bytebase/bytebase` |
| Standing compute | None | None | None | None | **Server + metadata PostgreSQL** |
| **Iceberg on S3 Tables** | **Not feasible**: no Athena/Trino/Spark/Iceberg plugin; Databricks support covers only Delta in Unity Catalog | **Not feasible**: no extension; vendor says Iceberg on S3 is unsupported; `DATABASECHANGELOG` lock needs transactional UPDATE | **Not feasible**: no Athena/Trino/Spark/REST driver; Iceberg support is Snowflake-only (Pro) | **Not feasible**: PostgreSQL wire protocol and `pg_catalog` only | **Not feasible on S3 Tables**: Trino and Databricks only, change workflow only, needs a standing Trino cluster |

**The two AWS-hosted samples** were read for patterns:

| Sample | What it does | Fit | Iceberg on S3 Tables |
|---|---|---|---|
| `aws-samples/rds-db-schema-migrations-cicd` (MIT-0, last real commit 2023-05) | CDK v1 pipeline. A CodeBuild post-deploy step invokes a VPC Lambda that runs Knex.js `migrate.latest()`, with a Secrets Manager password. | **Pattern only.** It confirms the idea of CI invoking an in-VPC runner on demand, plus a cross-account role. Blocking problems: CDK v1, no IAM auth, no checksums, no plan or validate, migrations baked into the Lambda, 15-minute ceiling. | **Feasible with caveats, for the pattern only.** Knex has no Athena or Iceberg dialect. A runner could send Athena DDL, but history and the lock must live elsewhere. |
| `ziedbentahar/db-schema-migration-with-custom-resources` (**no licence**, last commit 2023-06) | CDK custom resource. A Lambda runs node-pg-migrate on SQL files, re-triggered by a hash of the migrations directory. | **Not a fit.** It ties migrations to the IaC apply, so content and results land in deployment state, which FR-021 forbids. No IAM auth, no dry run, static CI keys. Without a licence the code cannot be reused. | Same as above: pattern only, and the IaC-lifecycle coupling remains. |

### Iceberg / S3 Tables findings

- The S3 Tables control API has `CreateTable` with a schema but **no schema-update call**. Schema evolution
  goes through an Iceberg client committing against the **S3 Tables Iceberg REST endpoint**
  (`s3tables.<region>.amazonaws.com/iceberg`, SigV4) or the Glue Iceberg REST endpoint. Clients are
  PyIceberg, Spark or Trino.
- Athena DDL against `s3tablescatalog/<bucket>` supports `CREATE TABLE`, `ALTER TABLE ADD COLUMNS`,
  `DROP COLUMN` and `CHANGE COLUMN`. It does not support table rename, views or `ALTER DATABASE`, and DDL
  needs the Glue integration.
- `aws_s3tables_table.metadata.iceberg.schema` (provider 6.2.0 and later) forces **replacement** on any
  schema change. Terraform can therefore create tables but must not evolve them; use
  `ignore_changes = [metadata]` when it creates them.
- Iceberg DDL is one atomic metadata commit per statement. It has no multi-statement transactions and no
  locks. That breaks the target-side history tables and locks that Flyway, Liquibase and Atlas assume.
- **Conclusion**: the PostgreSQL migration tool cannot be the Iceberg tool. What can be shared is the
  **runner and the GitOps protocol**: the same task image, bundle, modes, result file and workflow. The
  Iceberg engine would apply ordered files through PyIceberg (`table.update_schema()` via the S3 Tables REST
  endpoint), with its history and lock kept in Aurora (`pg_advisory_lock`) and a `schema_version` table
  property stamped on each table. This is left to a follow-up spec (see Complexity Tracking).

### Decision

**Flyway Community, inside a module-built runner image.**

Atlas is the strongest alternative. Its tiny image and native IAM tokens are real advantages. It
loses on two MUSTs:

- it has no repeatable scripts (FR-005);
- it lets an applied file through after it is edited and re-hashed (FR-007).

Lint is also a licensing risk: in the default binary it is a Pro feature, and the community docs
contradict each other.

Flyway's paid features are not needed. The entrypoint provides them with standard PostgreSQL client tools:

- validate is `psql` running inside a single transaction that is rolled back;
- the destructive check is a scan of the pending files;
- drift is a comparison of `pg_dump --schema-only` output.

Liquibase was rejected for three reasons:

- its non-OSI licence;
- its stale-lock behaviour;
- it offers nothing Flyway lacks for plain SQL files.

pgschema and Bytebase do not fit the versioned model, or the rule against standing compute.

A custom image is needed whichever tool is chosen. No upstream image can fetch an S3 bundle, verify a
digest, mint an IAM token, take the run lock, and run `pg_dump`.

## Technical Context

**Cloud Provider**: AWS, in every region of `001` where ECS Fargate (ARM64), ECR pull-through cache for
ECR Public, and IAM database authentication are available. That is every commercial region the root module
supports.

**IaC Tool**: Terraform >= 1.11, unchanged.

**Provider Versions**: `hashicorp/aws >= 6.50`, the same as the root module and the other submodules. No
other providers are needed: no `random`, no `time`, no `null`.

**Module Versions**: No external modules (Principle VII). The runner image is versioned with the module:
`public.ecr.aws/kbrockhoff/pgaurora-migrator:<module version>`, and the default is pinned by digest in
`modules/schema-migrations/locals.tf`, updated by the release workflow.

**Runner image contents** (pinned in `modules/schema-migrations/runner/Dockerfile`):
- Alpine 3.25, pinned by digest;
- `postgresql17-client` 17.x: psql and pg_dump, which read 15–17 servers. The binaries live in
  `/usr/libexec/postgresql17`, so PATH is set to include it;
- `openjdk21-jre-headless`. Flyway 13 needs Java 21;
- Flyway Community 13.15.0. It is the **no-JRE** tarball from GitHub Releases, because Flyway ships no
  Linux ARM64 bundle, and its SHA-256 is pinned in the Dockerfile. Every JDBC driver except PostgreSQL is
  pruned out;
- `aws-cli` 2.x, `jq`, `coreutils`;
- the RDS global CA bundle;
- the `migrate` entrypoint (POSIX sh).

The image sets `REDGATE_DISABLE_TELEMETRY=true`. Community edition needs no `flyway auth`.

It runs as non-root on a read-only root filesystem, with `/tmp` as a writable volume. The size budget is
under 300 MB compressed. The build checks it (enriched: the AWS CLI and the JRE are about 320 MiB
installed).

**Curated Modules**: None (Principle VII).

**State Backend**: Consumer's choice. The submodule stores no migration content in state (FR-021).

**Environment Strategy**: one submodule instance per database per environment, each in its environment's
stack and state. Promotion happens in the caller's workflow, not in Terraform.

**Testing**:
- Terratest plan-only tests in `test/schema_migrations_test.go` with fixtures for defaults, Enhanced tier,
  trust scope, existing ECS cluster and role-only mode, and invalid inputs.
- Runner tests: `make test-runner` runs the image against a local `postgres:17` container in password
  mode, which is test only. It covers every mode, checksum failure, the lock, the destructive gate,
  non-transactional scripts and repeatable scripts.
- `actionlint` on the reusable workflow in CI.
- `hadolint` and a Trivy image scan on the runner.

**Security Scanning**: Checkov (existing CI). Trivy for the runner image (HIGH and CRITICAL fail the image
build). Inline Checkov skips carry a stated reason.

**Cost Estimation**: `modules/cost-estimation` gains `s3_storage_gb`, `ecr_storage_gb` and
`scheduler_invocations` inputs. It reuses the existing Fargate, log and alarm inputs. The submodule calls
it internally with overridable assumptions (30 ten-minute runs a month) and exposes
`monthly_cost_estimate` (enriched: see modules.md §4).

**Target Environments**: all `environment_type` values. Baseline is Ephemeral, Development and Testing.
Enhanced is UAT, Production and MissionCritical.

**Compliance**: SOC 2 CC8.1 and PCI-DSS 6.5 change management, through PR review, environment approval
and the run history (spec Compliance).

## Principles Check

| Principle | Gate | How this plan meets it |
|---|---|---|
| I. Secure by default | PASS | IAM database auth only. TLS `verify-full` with the RDS CA bundle. The task has no public IP and its SG has no ingress. Egress is limited to the cluster SG on the database port, plus 443. The bucket is SSE-KMS with the module key, blocks public access, is versioned, and denies non-TLS. OIDC trust is limited to listed `sub` values, one instance per environment, so PRs reach only Development. Validate is off by default in Enhanced tiers, so PRs never hold locks on production. The destructive gate is on in Enhanced tiers. |
| II. Resilience by criticality | PASS | No runtime dependency: a runner failure only delays a migration. Forward-only migrations, with documented point-in-time restore (FR-009). The task runs in the cluster's subnets (two or more AZs from root `subnet_ids`). |
| III. Cost by environment | PASS | No standing compute (about USD 0.03 to 0.13 a month idle). Log and bundle retention by tier. The cost estimate is visible before apply. |
| IV. Operability | PASS | Logs go to an encrypted log group with tiered retention. A metric-filter alarm on failed and abandoned runs routes to the cluster's topic when alarms are on. Killed runs are caught by the child-process design, the TERM trap and the abandoned-run sweep. Each run writes `result.json` and `summary.md`, plus a schema snapshot. There is an optional scheduled drift check. |
| V. Compliance without imposing it | PASS | Approvals and extended retention are opt-in. Log retention moves to 365 days when the consumer sets `retention.extended = true`, which they do when the cluster's `compliance_config` asks for extended retention. |
| VI. Small, stable contract | PASS | No root inputs or outputs change. The submodule has typed object inputs with validation. The workflow's inputs and outputs are versioned with the module. A new submodule is a MINOR release. |
| VII. Explicit dependencies | PASS | Every cluster fact comes from root outputs passed in by the consumer. No lookups by naming convention, and no third-party modules. |
| VIII. Credentials out of code and state | PASS | No secrets anywhere. Tokens are minted inside the task from the task role. Migration content reaches the runner only at run time. Results never contain row data. |
| IX. Validate before commit | PASS | `make pre-commit` covers the new submodule and example. CI gains actionlint, hadolint and Trivy. Plan-only tests and runner tests are listed under Testing. |
| X. Companion submodules in lockstep | PASS | A new `modules/deployer` statement set (`schema-migrations.tf`) and a `modules/cost-estimation` block ship in the same change. |

### Post-design re-evaluation (enriched)

Every gate still passes after enrichment. Design changes since the first pass:

- **I**: trust is tightened with `job_workflow_ref`, plus optional `repository_id`. ECS Exec is denied.
  The bundle check moves to the runner, because IAM cannot require upload checksums.
- **III**: the idle estimate drops to USD 0.03, or 0.13 with the alarm, using Pricing API numbers.
- **VI**: the workflow takes variables, not secrets. The root contract is still unchanged.
- **IX**: CI adds `zizmor`, shellcheck and a size budget for the image.
- **X**: deployer and cost-estimation changes are specified in modules.md §4.

No principle needs a deviation entry.

## Infrastructure Architecture

### Compute Resources

- **ECS cluster**: created per instance (`<name_prefix>-<instance>-migrate`, Container Insights off), or an
  existing cluster ARN passed in (`runner.ecs_cluster_arn`). It has no capacity providers beyond `FARGATE`.
- **Task definition** `<name_prefix>-<instance>-migrate`:
  - platform: Fargate, `LINUX/ARM64` by default (`X86_64` selectable), platform version `LATEST`;
  - size: CPU 512, memory 1024 by default, configurable up to 4 vCPU / 8 GB;
  - ephemeral storage 21 GB (the default);
  - one container, `migrate`, with a read-only root filesystem, `/tmp` as a task volume, and user `10001`;
  - no port mappings;
  - logs through the `awslogs` driver.
- **Static task environment**:
  - `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `AWS_REGION`;
  - `HISTORY_SCHEMA`, `MANAGED_SCHEMAS`, `LOCK_TIMEOUT`, `STATEMENT_TIMEOUT`, `RUN_TIMEOUT`;
  - `DESTRUCTIVE_GATE`, `ALLOW_VALIDATE`, `OUT_OF_ORDER`, `BASELINE_VERSION`;
  - `ARTIFACT_BUCKET`, `INSTANCE_NAME`.
- **Per-run environment**, set through `RunTask` overrides by the workflow: `MODE`, `BUNDLE_KEY`,
  `BUNDLE_SHA256`, `GIT_COMMIT`, `RUN_ID`, `RUN_URL`, `ACTOR`.
- **`migrate` entrypoint flow**:
  1. Prepare `/tmp/work` and set the traps:
     - EXIT always emits a final `MIGRATION_RESULT status=<s>` log line and uploads `result.json`;
     - TERM and INT stop the child tool, record `status=failed reason=terminated`, and exit.

     The shell stays PID 1 and runs Flyway, psql and pg_dump as **child processes**. A container
     out-of-memory kill takes the largest process (the JVM), not the shell, so the shell still reports
     the failure. `StopTask` and Fargate task retirement send SIGTERM first; the task definition sets
     `stopTimeout = 120` so the trap has time to report (FR-027).
  2. Download the bundle, check its SHA-256 against `BUNDLE_SHA256` and the S3 additional checksum, and
     extract it. Archives with absolute paths, `..` or symlinks are refused.
  3. Mint a token with `aws rds generate-db-auth-token` (local SigV4, no API call), and export it as
     `PGPASSWORD` / `FLYWAY_PASSWORD`. A new token is minted before each tool invocation, because a
     token lasts 15 minutes.
  4. Open a `psql` coprocess that takes the run lock with `pg_try_advisory_lock(hashtext('pgaurora-migrate:' || HISTORY_SCHEMA))`.
     It retries every 5 seconds up to the queue limit (default 10 minutes), then fails clearly (FR-013).
     The docs do not say that `lock_timeout` covers advisory locks, so the plan does not rely on it
     (enriched). Flyway's own lock still applies inside.
  5. **Sweep abandoned runs**: any `migration_runs` row still `running` with `started_at` older than
     `RUN_TIMEOUT` + 10 minutes is a run that was killed before it could report (for example SIGKILL after
     the stop timeout). Each one is set to `status=abandoned`, and the runner emits
     `MIGRATION_RESULT status=abandoned run=<old id>`, which the failure alarm counts. Every mode does this
     sweep, including the scheduled drift check, so a lost run is reported no later than the next run or
     check (FR-027).
  6. Insert a row into `<history_schema>.migration_runs` (created if missing) with run ID, mode, commit,
     actor, run URL, start time and the version before.
  7. Run the mode:
     - **plan**: `flyway info -outputType=json` gives the pending versioned and repeatable scripts. Each
       pending file is scanned for destructive statements (see Security) and for a `.sql.conf` that sets
       `executeInTransaction=false`.
     - **validate**: refused unless `ALLOW_VALIDATE=true`. Runs `psql -v ON_ERROR_STOP=1 --single-transaction`.
       It applies the pending transactional files in Flyway order, with `SET LOCAL lock_timeout` and
       `statement_timeout`, then `ROLLBACK`. Non-transactional files are reported as `not_validated`.
       Placeholder replacement is off in Flyway, so `psql` and Flyway run the same SQL.
     - **apply**: plan, then the destructive gate, then `flyway migrate`. Flyway auto-detects statements
       that cannot run in a transaction; a `.sql.conf` with `executeInTransaction=false` makes it
       explicit. Settings:
       - `validateOnMigrate=true`, `cleanDisabled=true`, `placeholderReplacement=false`;
       - `postgresql.transactional.lock=false` (a session lock, so `CREATE INDEX CONCURRENTLY` works);
       - `outOfOrder=<cfg>`, `baselineOnMigrate=<baseline set>`;
       - an `afterConnect.sql` callback, generated into `/tmp/work/callbacks`, containing
         `SET lock_timeout=…; SET statement_timeout=…`. `initSql` is removed in Flyway 13 (enriched).

       Afterwards, `pg_dump --schema-only --lock-wait-timeout=<lock_timeout> -n <managed schemas>` writes the snapshot to
       `snapshots/runs/<run-id>/schema.sql` and `snapshots/latest.sql` (FR-028).
     - **repair**: `flyway repair`. The run row records `mode=repair` and the checksums it changed (FR-007).
     - **drift**: compares `pg_dump --schema-only` with `snapshots/latest.sql` and reports any difference as
       `status=drift`.
  8. Update the run row with the end time, the version after, the status and an error position if any.
     Write `runs/<run-id>/result.json` (FR-017 schema) and `summary.md`.
  9. Exit codes: 0 means ok, 2 failed, 3 lock timeout, 4 bundle verification failed, 5 destructive gate,
     6 drift found.
- **Run timeout**: the entrypoint wraps the whole run in `timeout ${RUN_TIMEOUT}` (default 60 minutes). The
  workflow also stops the task with `ecs:StopTask` if it is still running 5 minutes after that limit.
- **Optional drift schedule**: an EventBridge Scheduler schedule (`drift_check.schedule`, default null)
  runs the task with `MODE=drift`. The scheduler has its own role, limited to `ecs:RunTask` on this task
  definition and `iam:PassRole` for its two roles.

### Data Storage

- **Artifact bucket** `<name_prefix>-<instance>-migrate-<account>-<region>`, using an account-regional
  name, or a consumer-supplied name:
  - SSE-KMS with `kms_key_arn` (the root `kms_key_arn` output) and an S3 Bucket Key;
  - versioning on; Block Public Access on all four settings; ownership `BucketOwnerEnforced`;
  - a bucket policy denying non-TLS, unencrypted puts and other KMS keys.
  - Prefixes:
    - `bundles/<commit>/<sha256>.tar.gz`: written by the pipeline role, read by the task role;
    - `runs/<run-id>/{result.json,summary.md}`: written by the task, read by the pipeline;
    - `snapshots/…`: written and read by the task, read by the pipeline.
  - Lifecycle:
    - `bundles/` and `runs/`: expire after 90 days in Baseline and 400 days in Enhanced
      (`bundle_retention_days`);
    - `snapshots/latest.sql`: kept (current version);
    - noncurrent versions: expire after 30 days;
    - incomplete multipart uploads: abort after 7 days.
  - `force_destroy` defaults to false in Enhanced tiers and true in Baseline tiers.
- **Database objects** (created by the runner, never by Terraform):
  - `<history_schema>.flyway_schema_history` (Flyway's table);
  - `<history_schema>.migration_runs` (run ID, mode, commit, actor, run URL, start and end, version before
    and after, status, error).

  `history_schema` defaults to `schema_migrations`. The consumer lists it in the migrator user's
  `schemas`, so the root setup creates it with CREATE granted to the migrator. Removing the submodule
  leaves both tables, and every migrated object, in place (FR-029).
- **Pipeline config parameter**: an SSM Parameter Store `String` at `/<name_prefix>/schema-migrations/<instance>`.
  It holds non-secret JSON: ECS cluster ARN, task definition family, container name, subnets, security
  group, bucket, log group, region and a `validate_allowed` flag. The workflow needs only this name and the
  role ARN (FR-025).

### Networking

- The task runs in the subnets passed in, normally the root `subnet_ids` output (private, two or more AZs),
  with `assignPublicIp=DISABLED`.
- **Security group** `<name_prefix>-<instance>-migrate`: no ingress.
  - Egress TCP `port` to the cluster SG (root `security_group_id`).
  - Egress TCP 443 for S3, ECR, CloudWatch Logs and STS through the VPC's own endpoints or NAT. The
    destination comes from `network.api_egress`:
    - `prefix_list_ids` (for example the S3 gateway endpoint's managed prefix list) and `cidr_blocks`
      (for example the interface endpoints' subnet ranges) each create one rule per entry;
    - when both are empty (the default), there is a single rule to `0.0.0.0/0`, with the Checkov skip and
      its reason, as in `cdc-debezium`.

    The README shows how to narrow it. A fully narrowed configuration needs VPC endpoints for S3, ECR API
    and DKR, and CloudWatch Logs, because NAT destinations cannot be listed (spec Security NFR).
- **Cluster ingress**: `aws_vpc_security_group_ingress_rule` on the cluster SG from the runner SG on
  `port`. `cluster_ingress = true` by default, because this submodule is always called standalone.
- **Required reachability**, documented and not created:
  - ECR API and DKR, plus the S3 gateway endpoint (image layers, bundles);
  - CloudWatch Logs;
  - STS, for the task role credentials.

  No RDS API call is needed: the IAM token is signed locally.
- **Image supply**: an ECR pull-through cache rule for `public.ecr.aws` under
  `<name_prefix>-<instance>-ecrpublic`, or an existing rule's prefix. No credentials are needed for ECR
  Public. A repository creation template sets IMMUTABLE tags, KMS encryption and keep-last-5, as in
  `cdc-debezium`.
  The first pull of a new image tag may need a route to the internet even with ECR VPC endpoints, so
  the README calls this out next to the reachability list (enriched). The execution role needs
  `ecr:BatchImportUpstreamImage` and `ecr:CreateRepository` on the cache prefix.

### Security

- **Database identity**: the consumer declares the migrator in the root module:

  ```hcl
  users_config = { app_users = { schema_migrator = { auth = "iam", access = "read_write",
                   schemas = ["schema_migrations", "app"] } } }
  ```

  and passes `module.cluster.app_user_connect_arns["schema_migrator"]` to the submodule.
  - The root setup grants `rds_iam`, CONNECT and TEMPORARY, `USAGE, CREATE` on the listed schemas, and
    default privileges for every other user's declared access (FR-019).
  - The migrator is never superuser and has no CREATEROLE or replication privilege (FR-018).
  - **Ownership caveat**: PostgreSQL lets only an object's owner ALTER it. Existing objects created by
    other users must be reassigned once to `schema_migrator`, and other read-write app users should stop
    creating DDL in managed schemas. The README gives the one-off `ALTER … OWNER TO` statement for
    `setup_config.additional_sql_statements`.
- **IAM roles** (all built with `aws_iam_policy_document`, tagged, with `<name_prefix>-<instance>-migrate-*` names):
  - **Task execution role**: ECR pull from the cache prefix (including `ecr:BatchImportUpstreamImage`
    and `ecr:CreateRepository` for the cache), `logs:CreateLogStream` and `logs:PutLogEvents` on the log
    group, and `kms:Decrypt` for the image.
  - **Task role**:
    - `rds-db:connect` on the migrator's connect ARN;
    - S3 `GetObject` on `bundles/*`;
    - S3 `GetObject` and `PutObject` on `runs/*` and `snapshots/*`;
    - `kms:Decrypt` and `kms:GenerateDataKey` on the key, through S3 only (`kms:ViaService`).

    Nothing else: no ECS access, no Secrets Manager.
  - **Pipeline role** (FR-020): trust is `sts:AssumeRoleWithWebIdentity` from
    `pipeline_identity.oidc_provider_arn`. The conditions are `aud = sts.amazonaws.com` and
    `sub` `StringLike` one of `pipeline_identity.subjects`, for example
    `repo:acme/orders:environment:production` or `repo:acme/orders:pull_request`. Validation rejects a bare
    `*` and any subject without `repo:` and an owner.

    There is also a condition on `token.actions.githubusercontent.com:job_workflow_ref`: `StringLike` one
    of `pipeline_identity.workflow_refs`, which defaults to
    `kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@refs/tags/v*`. So only the
    released shared workflow can assume the role, never ad hoc steps in the caller (enriched: AWS supports
    this GitHub claim). Permissions:
    - `ssm:GetParameter` on its parameter;
    - S3 `PutObject` on `bundles/*`. No IAM condition can require a SHA-256 checksum (enriched). The
      workflow uploads with `--checksum-sha256`, and the runner checks it.
    - S3 `GetObject` on `runs/*` and `snapshots/*`;
    - KMS through S3;
    - `ecs:RunTask` on the task definition family ARN, with an `ecs:cluster` condition;
    - `ecs:DescribeTasks` and `ecs:StopTask` with an `ecs:cluster` condition;
    - `iam:PassRole` on the task and execution roles, with `iam:PassedToService = ecs-tasks.amazonaws.com`;
    - `logs:GetLogEvents` and `logs:FilterLogEvents` on the log group;
    - an explicit **Deny** of `ecs:RunTask` when `ecs:enable-execute-command` is true, so no pipeline can
      open a shell in the runner (enriched).

    An optional `token.actions.githubusercontent.com:repository_id` condition uses immutable repository
    IDs (`pipeline_identity.repository_ids`).

    `pipeline_identity.create_role = false` outputs the policy JSON instead, for attaching to an existing
    role such as one from `terraform-aws-cicdrole`.
  - **Scope by environment, not by mode**: `ecs:RunTask` cannot condition on container overrides, so
    a role that may start the task may start it in any mode. Restriction therefore comes from the trust
    subjects of each environment's own instance:
    - the Development instance trusts `repo:<org>/<repo>:pull_request` and `…:ref:refs/heads/main`;
    - UAT, Production and MissionCritical instances trust only `…:environment:<name>`, which GitHub issues
      only after the environment's protection rules pass.

    A pull request can therefore reach only Development. Fork PRs get no OIDC token.
  - **PR-authored SQL runs in Development**: validate executes the PR's SQL against Development inside a
    rolled-back transaction. That is inherent to FR-015 and is documented. To keep the rollback real, the
    entrypoint refuses files containing transaction control (`BEGIN`, `COMMIT`, `ROLLBACK`, `END`,
    `SAVEPOINT` outside function bodies, and `\` psql meta-commands) in every mode.
- **Destructive gate** (FR-016): before running, the entrypoint removes comments and quoted strings and
  then matches these patterns:
  - `DROP (TABLE|SCHEMA|COLUMN|VIEW|MATERIALIZED VIEW|SEQUENCE|TYPE|FUNCTION|PROCEDURE|INDEX|TRIGGER|POLICY)`;
  - `TRUNCATE`;
  - `ALTER TABLE … DROP`;
  - `DELETE FROM` without `WHERE`.

  Matches are listed in every plan. With `DESTRUCTIVE_GATE=true`, the default in Enhanced tiers, apply
  exits with code 5 unless the file contains a `-- pgaurora:allow-destructive <reason>` line. The marker
  is in the file, so it gets reviewed in the PR.
- **Encryption**:
  - the bucket, log group, ECR cache repositories and SSM parameter (standard tier, not secret) use AWS
    defaults or the module key;
  - the log group is encrypted with the module key. To stay within the root key policy's existing log
    group allowance without changing the root module (FR-001), it is named
    `/aws/rds/cluster/<cluster_id>/schema-migrations/<instance>`, under the allowed
    `/aws/rds/cluster/<id>/*` pattern. S3 and ECR use of the key is granted through IAM, which the key's
    root-account statement allows.
- **TLS**: libpq `sslmode=verify-full` with `/etc/ssl/rds-global-bundle.pem`. Flyway JDBC uses
  `?sslmode=verify-full&sslrootcert=…`. pgjdbc ignores `ssl=true` once `sslmode` is set (enriched).
- **Supply chain**:
  - the image is built for `linux/arm64` and `linux/amd64` on the **release-please PR branch**, and its
    digest is committed into `modules/schema-migrations/locals.tf` before the release merges. Each
    release tag therefore pins its own image (enriched: modules.md §4);
  - SBOM and provenance attestations are attached, and the image is signed with cosign keyless;
  - Trivy must pass;
  - it is pushed to ECR Public, and the module pins the default by digest;
  - consumers may set `runner.image_uri` to a mirror.

### Environment Configuration

Defaults are derived from `environment_type`. Any value can be overridden through the typed inputs.

| Setting | Ephemeral / Development / Testing | UAT | Production / MissionCritical |
|---|---|---|---|
| `lock_timeout` | 30s | 5s | 5s |
| `statement_timeout` | 15min | 15min | 15min |
| Run queue wait (FR-013) | 10min | 10min | 10min |
| `allow_validate` | true | true | **false** |
| Destructive gate | off | **on** | **on** |
| Log retention (days) | 7 | 90 | 90 (365 with `retention.extended`) |
| Bundle and run retention (days) | 90 | 400 | 400 |
| Bucket `force_destroy` | true | false | false |
| Failure alarm | follows `alarms.enabled` (off) | follows (off) | on |
| Drift schedule | null | null | null (recommended `rate(1 day)`) |

`None` takes the Development column for everything, so consumers set each value they care about.

**Workflow promotion** (caller example in `examples/schema-migrations/caller-workflow.yml`):

- **PR**: a `plan` + `validate` job against the Development instance, which posts a PR comment and job summary.
- **Push to main**: `bundle` (tar, then sha256, then upload as an actions artifact). Then the environment
  jobs run in order, each with `needs:` on the previous one: `development`, then `uat`, then `production`.
- **Each environment job** calls the reusable workflow with `environment: <name>`, so the consumer's GitHub
  environment protection, required reviewers included, gates Production (FR-024).
- **Same bundle everywhere**: every job uploads the same archive to its environment's bucket, and the
  runner checks the same digest.

**Reusable workflow** `.github/workflows/schema-migrations.yml`:

- Trigger: `on: workflow_call`.
- Inputs: `environment`, `aws-region`, `role-arn`, `config-parameter`, `mode` (`plan`, `validate`,
  `apply`, `plan-validate`, `plan-apply`, `repair` or `drift`), `migrations-path`, `bundle-artifact`
  (optional), `comment-on-pr` (default true), `timeout-minutes` (default 75).
- Outputs: `status`, `version-before`, `version-after`, `result-uri`, `bundle-sha256`.
- Callers keep `role-arn` and `config-parameter` in **GitHub environment variables**, not secrets, because
  they are not sensitive. This avoids the cross-org `secrets: inherit` limitation (enriched).
- Permissions requested: `id-token: write`, `contents: read`, `pull-requests: write` (only for comments).
- Actions are pinned by SHA.
- The workflow uses only `aws-actions/configure-aws-credentials` and the AWS CLI; there is no custom
  action.
- `concurrency: schema-migrations-${{ inputs.config-parameter }}` with `cancel-in-progress: false`. This
  is a second layer of mutual exclusion, on top of the database lock.

### Complexity Level

**Baseline** for Ephemeral, Development and Testing; **Enhanced** for UAT, Production and MissionCritical.
The architecture is the same in both. The tiers differ only in timeouts, gates, retention and alarms, as in
the table above.

Complexity Tracking:

| Item | Why it is needed | Simpler alternative rejected because |
|---|---|---|
| A module-built runner image, published to ECR Public | No upstream image can fetch and verify the bundle, mint IAM tokens, hold the run lock and take snapshots | Upstream `flyway/flyway` with an overridden command: no AWS CLI, no psql or pg_dump. Lambda: 15-minute ceiling and a 250 MB zip limit, and it still needs a container image. |
| Separate submodule instance and pipeline role per environment | `RunTask` overrides cannot be limited by IAM, so environment trust subjects are the only enforceable boundary | One shared instance or role across environments would let a PR identity reach Production |
| Log group under `/aws/rds/cluster/<id>/` | Keeps CMK log encryption with no root key policy change (FR-001) | A new root input or key-policy statement changes every consumer's plan |
| No root module change; migrator declared in `users_config` | The existing setup already creates IAM users with CREATE and default privileges | A dedicated root `migrations_config` adds a top-level input (Principle VI) |
| Iceberg / S3 Tables migrations deferred | Needs a second engine (PyIceberg) and a different permission set | Folding it in would double scope. The protocol is designed so it can be added later. Track it as a follow-up bead and spec. |

### State Management

- The submodule's state holds only infrastructure: roles, bucket, task definition, SG, parameter and
  alarm. It holds **no migration content, results or credentials**. Bundles are uploaded and runs started
  by the pipeline, outside Terraform, and there is no `aws_lambda_invocation` or `terraform_data` run
  trigger (FR-021).
- Consumers keep one state per environment (existing practice). Removing the submodule destroys only its
  own resources (FR-029). With `force_destroy = false`, the bucket must be emptied first, as the README
  documents.
- The submodule needs no state of its own beyond the consumer's backend. Migration state lives in the
  database history tables, which are the source of truth for each database's version.

## Project Structure

### Documentation (this infrastructure)

```text
specs/003-schema-migrations/
├── spec.md              # Infrastructure specification - /iac.specify
├── plan.md              # This file - /iac.plan
├── tasks.md             # Implementation tasks - /iac.tasks
└── checklists/
    └── requirements.md  # Spec quality checklist
```

### Source Code (repository root)

The existing Terraform module layout gets a new submodule, a runner image source, a reusable workflow, and
an example. The structure follows `modules/cdc-debezium`.

```text
modules/schema-migrations/
├── versions.tf          # terraform >= 1.11, aws >= 6.50
├── variables.tf         # enabled, name_prefix, tags, data_tags, environment_type, instance_name,
│                        # database {cluster_id, writer_endpoint, port, database_name, security_group_id,
│                        #   migrator_username, migrator_connect_arn}, network {vpc_id, subnet_ids},
│                        # cluster_ingress, kms_key_arn, history_schema, managed_schemas,
│                        # pipeline_identity {create_role, oidc_provider_arn, subjects},
│                        # runner {image_uri, cpu, memory, cpu_architecture, ecs_cluster_arn,
│                        #   create_pull_through_cache_rule, repository_prefix},
│                        # execution {lock_timeout, statement_timeout, queue_timeout, run_timeout,
│                        #   allow_validate, destructive_gate, out_of_order, baseline_version},
│                        # retention {log_days, bundle_days, extended}, alarms {enabled, sns_topic_arn},
│                        # drift_check {schedule}
├── locals.tf            # environment defaults table, names, pinned image digest
├── main.tf              # ECS cluster, log group, SSM pipeline config parameter
├── task.tf              # task definition
├── storage.tf           # artifact bucket, policy, encryption, versioning, lifecycle
├── network.tf           # runner SG, egress rules, cluster ingress rule
├── image.tf             # ECR pull-through cache rule for public.ecr.aws, creation template, role
├── iam.tf               # execution, task, pipeline and scheduler roles
├── monitoring.tf        # metric filter + failure alarm, optional drift schedule
├── outputs.tf           # pipeline_role_arn, pipeline_policy_json, config_parameter_name,
│                        # artifact_bucket_name, task_definition_arn, ecs_cluster_arn, log_group_name,
│                        # security_group_id, image_uri
├── README.md            # terraform-docs + usage, file conventions, repair, marker, rollback, expand/contract
└── runner/
    ├── Dockerfile       # Alpine 3.25 + postgresql17-client + JRE 21 + Flyway CE 13.15.0 (no-JRE) + aws-cli + CA bundle
    ├── migrate          # POSIX sh entrypoint (modes, lock, gate, snapshot, result)
    ├── lib/             # destructive.awk, result.jq, runs.sql
    └── test/            # compose file + bats tests against postgres:17
.github/workflows/
├── schema-migrations.yml        # reusable workflow (workflow_call) - the shared workflow (FR-022)
├── runner-image.yml             # build, scan, sign, push the runner image on the release-please PR branch
└── terraform-ci.yml             # + actionlint, hadolint, runner tests
examples/schema-migrations/
├── main.tf              # cluster (with schema_migrator user) + submodule
├── variables.tf / outputs.tf / versions.tf
├── migrations/          # V1__create_orders.sql, V2__add_index.sql (+ .sql.conf), R__orders_view.sql
└── caller-workflow.yml  # sample app-repo workflow: PR plan/validate, main → dev → uat → prod
modules/deployer/schema-migrations.tf    # deploy permissions for the submodule (Principle X)
modules/cost-estimation/                 # + schema_migrations block (locals.tf, main.tf, variables.tf)
test/
├── schema_migrations_test.go            # plan-only tests
└── fixtures/schema-migrations-*/        # defaults, enhanced, role-only, existing-cluster, invalid
```

**Structure rationale**: the submodule is standalone because the platform team composes it with root
outputs, one instance per database. Putting it inside the root module would add a top-level input and
couple pipeline identities to the cluster lifecycle. The reusable workflow lives in this repository, as
decided in clarification Q3, so one release tag pins both.
