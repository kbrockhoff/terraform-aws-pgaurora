---

description: "Task list for GitOps Database Schema Migrations"
---

# Tasks: GitOps Database Schema Migrations

**Input**: design documents in `/specs/003-schema-migrations/`: spec.md, plan.md (enriched), research.md,
architecture.md, modules.md and quickstart.md. They are cited below as Spec, Plan, Res, Arch, Mod and QS.

**Organization**: tasks are grouped by tier, in dependency order:

1. Setup & Spikes
2. Network & Security Foundation
3. Compute & Data (runner image, storage, task)
4. Application (observability, workflows)
5. Companion Submodules
6. Examples & Tests
7. Polish

## Format: `[ID] [P?] Description`

- **[ID]**: sequential task number, in execution order
- **[P]**: can run in parallel with the other [P] tasks in the same phase (different files, no data
  dependency)
- Every description names the exact file or files it changes

## Path Conventions

- The root module is at the repository root. There is no `iac/` directory. **The root module's `.tf`
  files do not change** (FR-001); only `README.md` and `examples/complete/` do.
- New submodule: `modules/schema-migrations/`. Runner image source: `modules/schema-migrations/runner/`.
- New workflows: `.github/workflows/schema-migrations.yml` (reusable) and
  `.github/workflows/runner-image.yml`.
- New example: `examples/schema-migrations/`. New fixtures: `test/fixtures/schema-migrations-*/`.
- Tests:
  - Go plan tests in `test/schema_migrations_test.go`;
  - mock-provider tests in `tests/schema_migrations.tftest.hcl`;
  - runner tests in `modules/schema-migrations/runner/test/`.

---

## Phase 1: Setup & Spikes

**Purpose**: the submodule's contract and defaults, the runner skeleton, and local checks of the facts the
runner depends on. The spikes need Docker only; no AWS account is required, except S4.

- [X] T001 Create the submodule scaffold:
  - `modules/schema-migrations/versions.tf`: `required_version = ">= 1.11"` and
    `hashicorp/aws >= 6.50`, matching `modules/cdc-debezium/versions.tf`;
  - empty `main.tf`, `task.tf`, `storage.tf`, `network.tf`, `image.tf`, `iam.tf`, `monitoring.tf`,
    `cost.tf` and `outputs.tf`, each with a header comment naming the FRs it covers (Mod §1 Resources).
- [X] T002 Add every input to `modules/schema-migrations/variables.tf`, exactly as in Mod §1 Inputs, with
  descriptions in the `cdc-debezium` heredoc style. The inputs are: `enabled`, `name_prefix`, `tags`,
  `data_tags`, `environment_type`, `instance_name`, `database`, `network`, `cluster_ingress`,
  `kms_key_arn`, `history_schema`, `managed_schemas`, `pipeline_identity`, `runner`, `execution`,
  `retention`, `alarms`, `drift_check` and `artifact_bucket`. Validation blocks:
  - `name_prefix` uses the root regex;
  - `instance_name` matches `^[a-z][a-z0-9-]{0,14}[a-z0-9]$`;
  - `history_schema` and every `managed_schemas` entry match `^[a-z_][a-z0-9_]{0,62}$`, and
    `managed_schemas` is non-empty;
  - `migrator_connect_arn` is an rds-db ARN that ends in `/<migrator_username>`;
  - `kms_key_arn` matches `^arn:aws[a-z-]*:kms:`;
  - `network.api_egress.prefix_list_ids` entries match `^pl-[0-9a-f]+$`, and `cidr_blocks` entries are
    valid IPv4 CIDRs other than `0.0.0.0/0` (Mod §1, C1);
  - `pipeline_identity.subjects` entries match `^repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.*-]+:.+$`, and a bare
    `*` is rejected;
  - `max_session_duration` is between 3600 and 43200;
  - `runner.cpu_architecture` is `ARM64` or `X86_64`, and `runner.cpu`/`memory` is a valid Fargate pair
    up to 4096/8192;
  - `runner.repository_prefix` is required when `create_pull_through_cache_rule = false`;
  - `execution` durations match `^[0-9]+(ms|s|min|h)$`;
  - `retention.log_days` is a valid CloudWatch value, and `bundle_days` is between 1 and 3650;
  - `drift_check.schedule` is null or matches `^(rate|cron)\(`.
- [X] T003 Write `modules/schema-migrations/locals.tf`:
  - an environment defaults map with the exact values of Arch §7 (`lock_timeout`, `statement_timeout`,
    `queue_timeout`, `run_timeout`, `allow_validate`, `destructive_gate`, `log_days`,
    `log_days_extended`, `bundle_days`, `force_destroy`, `alarms_enabled`); `None` uses Development;
  - resolved locals that `coalesce` each input with its default;
  - `base_name = "${var.name_prefix}-${var.instance_name}-migrate"`;
  - `log_group_name = "/aws/rds/cluster/${var.database.cluster_id}/schema-migrations/${var.instance_name}"`
    (Res §1.10);
  - `bucket_name`, `config_parameter_name = "/${var.name_prefix}/schema-migrations/${var.instance_name}"`
    and `repository_prefix`;
  - `default_image = "public.ecr.aws/<alias>/pgaurora-migrator@sha256:<digest>"`, using the alias and the
    bootstrap image digest recorded by T009, with a `# runner-image.yml updates this digest on each release`
    comment. Until T009 is done, use an obviously invalid all-zero digest, and let the T011 checkpoint
    fail on it;
  - `image_uri`: `runner.image_uri` if set, otherwise the pull-through URI
    `<account>.dkr.ecr.<region>.amazonaws.com/<repository_prefix>/kbrockhoff/pgaurora-migrator@sha256:…`;
  - module metadata tags, as in the other submodules;
  - `data "aws_region"`, `data "aws_caller_identity"` and `data "aws_partition"`.
- [X] T004 [P] Create the runner skeleton:
  - `modules/schema-migrations/runner/Dockerfile`, with `ARG`s for the Alpine 3.25 digest,
    `FLYWAY_VERSION=13.15.0` and `FLYWAY_SHA256`;
  - an empty `migrate` (POSIX sh, `set -eu`);
  - empty `lib/destructive.awk`, `lib/runs.sql` and `lib/result.jq`;
  - `runner/test/compose.yaml` (services `postgres:17` and `runner` built from `..`);
  - `runner/.dockerignore`;
  - `runner/README.md`, stating the image contract in Mod §3.
- [X] T005 [P] **Spike S1 (image build)**:
  1. In `runner/Dockerfile`, install `postgresql17-client`, `openjdk21-jre-headless`, `aws-cli`, `jq`,
     `coreutils` and `ca-certificates`.
  2. Download `flyway-commandline-${FLYWAY_VERSION}.tar.gz` from GitHub Releases and verify its SHA-256.
  3. Prune `drivers/` to the PostgreSQL jar and remove any `jre/`.
  4. Add `/usr/libexec/postgresql17` to `PATH`.
  5. Fetch the RDS global CA bundle to `/etc/ssl/rds-global-bundle.pem`.
  6. Create user `10001` and set `ENV REDGATE_DISABLE_TELEMETRY=true`.

  Build for `linux/arm64` and `linux/amd64` with buildx. Record in `runner/README.md` the compressed
  sizes, which must be under 300 MB, and that `psql --version`, `pg_dump --version`, `flyway --version`
  and `aws --version` all work. If the image is over budget, stop and report before going on.
- [X] T006 [P] **Spike S2 (Flyway behavior)**: run a throwaway script from the session scratchpad
  (not committed) against `postgres:17` through `runner/test/compose.yaml`. Confirm each item and record
  the results in `runner/README.md` under "Verified behavior":
  - `flyway info -outputType=json` works in Community, with fields `migrations[].state`, `version`,
    `type` and `filepath`;
  - an `afterConnect.sql` callback in a `filesystem:` location sets `lock_timeout`;
  - `postgresql.transactional.lock=false` plus a `.sql.conf` with `executeInTransaction=false` applies
    `CREATE INDEX CONCURRENTLY`;
  - `validateOnMigrate` fails after an applied file is edited;
  - `repair` updates the checksum;
  - `placeholderReplacement=false` leaves `${x}` untouched.
- [X] T007 [P] **Spike S3 (validate in a transaction)**: with the same throwaway setup, confirm three
  things:
  - `psql --single-transaction -v ON_ERROR_STOP=1 -f a.sql -f b.sql` followed by a rollback leaves no
    change;
  - `-c 'ROLLBACK'` handling works: use the `\set` pattern, or wrap the files in an explicit
    `BEGIN; \i a.sql; \i b.sql; ROLLBACK;` driver file;
  - a `pg_try_advisory_lock` retry loop held by a background `psql` coprocess blocks a second runner.

  Record the chosen validate driver pattern in `runner/README.md`.
- [ ] T008 **Spike S4 (GitHub environment gate, needs a sandbox org and the user's approval)**: in a
  sandbox repository, make a caller workflow call a reusable workflow whose job sets
  `environment: ${{ inputs.environment }}` and prints its OIDC claims (`sub`, `job_workflow_ref`,
  `environment`). Confirm that:
  - the caller's environment's required reviewers pause the job;
  - `sub` = `repo:<caller>:environment:<name>`;
  - `job_workflow_ref` names the called workflow at the tag.

  Record the result in `specs/003-schema-migrations/research.md` §1.9, replacing the "needs checking"
  note. If reviewers do not apply, stop and report: the promotion design (FR-024) would need a caller-side
  environment job.
- [ ] T009 **Bootstrap image publishing (needs the user's approval; outside this repository's Terraform)**:
  1. In the publishing AWS account, create the ECR Public repository `pgaurora-migrator` in us-east-1,
     and request the custom registry alias `kbrockhoff`. Approval can take time, and the alias cannot be
     changed afterwards. Until it is approved, use the default alias.
  2. Create a GitHub OIDC push role trusted only for `repo:kbrockhoff/terraform-aws-pgaurora` on the
     `release-please--branches--main` ref and `workflow_dispatch` from `main`. It allows
     `ecr-public:GetAuthorizationToken`, `sts:GetServiceBearerToken` and the ECR Public push actions on
     that repository only. Add it to `terraform-aws-cicdrole`, or document the manual steps in
     `modules/schema-migrations/runner/README.md`.
  3. Set the repository secret `ECR_PUBLIC_PUSH_ROLE_ARN`.
  4. Build the S1 image and push it once as `v0.0.0-bootstrap`.
  5. Record the alias and digest in `modules/schema-migrations/locals.tf` (T003).
- [X] T010 Record the root plan baseline for FR-001:
  1. Before any other change lands, plan `examples/defaults` and `examples/complete` with the same
     variables the Go tests use;
  2. write the sorted resource addresses to `test/testdata/root-baseline-defaults.txt` and
     `test/testdata/root-baseline-complete.txt`;
  3. add a header comment with the commit SHA it was taken at.

  T051 (`TestRootUnchanged`) compares against these files.
- [ ] T011 Setup checkpoint: confirm that T009 and T010 are done, run `terraform -chdir=test/fixtures/schema-migrations-defaults init -backend=false` and
  `terraform -chdir=test/fixtures/schema-migrations-defaults validate` (the submodule needs the `aws.pricing`
  alias, which only a caller such as this fixture supplies), and record the outcomes of S1–S4. Every
  following phase depends on S1–S3 passing.

**Checkpoint**: the contract validates, the image builds within budget, and Flyway and psql behave as Res
§1.7 assumes.

---

## Phase 2: Network & Security Foundation

**Purpose**: the runner's security group and cluster ingress, and every IAM role. These block the task
definition and the pipeline.

- [X] T012 [P] Write `modules/schema-migrations/network.tf`, following `modules/cdc-debezium/network.tf`:
  - `aws_security_group.runner` named `local.base_name`, with no ingress and
    `create_before_destroy`;
  - `aws_vpc_security_group_egress_rule.to_cluster`: TCP `var.database.port` to
    `var.database.security_group_id`;
  - HTTPS egress (C1): `aws_vpc_security_group_egress_rule.to_aws_apis_prefix_list` (`for_each` over
    `network.api_egress.prefix_list_ids`) and `.to_aws_apis_cidr` (`for_each` over `cidr_blocks`), both
    TCP 443. When both lists are empty, add `.to_aws_apis_any` (TCP 443 to `0.0.0.0/0`, count 1) with a
    `#checkov:skip=CKV_AWS_382` reason;
  - `aws_vpc_security_group_ingress_rule.cluster_from_runner` on the cluster SG, with
    `count = var.cluster_ingress`.

  All resources take `count = var.enabled ? 1 : 0` and are tagged.
- [X] T013 [P] Write the execution role in `modules/schema-migrations/iam.tf`:
  - `aws_iam_role.execution` trusting `ecs-tasks.amazonaws.com`, with `aws:SourceAccount` and
    `aws:SourceArn` conditions on the task definition family;
  - an inline policy for `ecr:GetAuthorizationToken` (`*`);
  - `ecr:BatchCheckLayerAvailability`, `GetDownloadUrlForLayer`, `BatchGetImage`,
    `BatchImportUpstreamImage` and `CreateRepository` on `repository/<repository_prefix>/*`;
  - `logs:CreateLogStream` and `PutLogEvents` on the log group;
  - `kms:Decrypt` on `var.kms_key_arn` with `kms:ViaService` set to `ecr.<region>`.

  Use `aws_iam_policy_document` only.
- [X] T014 [P] Write the task role in `modules/schema-migrations/iam.tf`. It has these permissions, and
  nothing else (Plan §Security):
  - `rds-db:connect` on `var.database.migrator_connect_arn`;
  - `s3:GetObject` on `bundles/*`;
  - `s3:GetObject` and `PutObject` on `runs/*` and `snapshots/*`;
  - `s3:ListBucket`, limited by an `s3:prefix` condition to `snapshots/`;
  - `kms:Decrypt` and `GenerateDataKey` with `kms:ViaService` set to `s3.<region>`.
- [X] T015 Write the pipeline role in `modules/schema-migrations/iam.tf` (Plan §Security, Res §1.9), with
  `count = var.enabled && var.pipeline_identity.create_role`. Trust is
  `sts:AssumeRoleWithWebIdentity` from `oidc_provider_arn`, with these conditions:
  - `StringEquals` `token.actions.githubusercontent.com:aud = sts.amazonaws.com`;
  - `StringLike` `…:sub` in `subjects`;
  - `StringLike` `…:job_workflow_ref` in `workflow_refs` (omitted when the list is empty);
  - optionally `StringEquals` `…:repository_id` in `repository_ids`.

  Set `max_session_duration`. Put the permissions in a separate `data.aws_iam_policy_document.pipeline`,
  also exposed as `pipeline_policy_json`:
  - `ssm:GetParameter` on the parameter;
  - `s3:PutObject` on `bundles/*`, and `s3:GetObject` on `runs/*` and `snapshots/*`;
  - KMS through S3;
  - `ecs:RunTask` on `task-definition/<family>:*` with `ecs:cluster`;
  - **Deny** `ecs:RunTask` when `ecs:enable-execute-command = true`;
  - `ecs:DescribeTasks` and `ecs:StopTask` with `ecs:cluster`;
  - `iam:PassRole` on the task and execution roles with `iam:PassedToService = ecs-tasks.amazonaws.com`;
  - `logs:GetLogEvents` and `FilterLogEvents` on the log group.

  Depends on T013 and T014, which edit the same file.
- [X] T016 Write the scheduler role in `modules/schema-migrations/iam.tf`, with
  `count = var.enabled && var.drift_check.schedule != null`. It trusts `scheduler.amazonaws.com` with
  `aws:SourceAccount`, and allows `ecs:RunTask` on the family with `ecs:cluster` and `iam:PassRole` on the
  task and execution roles. Depends on T015.
- [X] T017 [P] Write `modules/schema-migrations/image.tf`, adapted from `modules/cdc-debezium/image.tf`:
  - `aws_ecr_pull_through_cache_rule.ecr_public` with `upstream_registry_url = "public.ecr.aws"`, no
    credential, and `count` on `runner.create_pull_through_cache_rule && runner.image_uri == null`;
  - `aws_ecr_repository_creation_template` with `applied_for = ["PULL_THROUGH_CACHE"]`, IMMUTABLE tags,
    KMS `var.kms_key_arn`, keep the last 5 images, and the `custom_role_arn` creation role and its
    policy.
- [X] T018 Network and security checkpoint:
  1. `terraform fmt -recursive modules/schema-migrations`;
  2. `terraform -chdir=modules/schema-migrations validate`;
  3. `tflint --chdir=modules/schema-migrations`;
  4. `checkov -d modules/schema-migrations --framework terraform --quiet`. Every finding is either fixed
     or skipped inline with a reason.

**Checkpoint**: every role and the SG validate. Policies have no `*` resources beyond
`ecr:GetAuthorizationToken`.

---

## Phase 3: Compute & Data Tier

**Purpose**: the runner entrypoint, the artifact bucket, the ECS cluster and task, and the run
configuration parameter.

### Runner entrypoint (`modules/schema-migrations/runner/`)

- [X] T019 Write the common functions and the exit trap in `runner/migrate` (Arch §2.3):
  - `log()`;
  - `fail <code> <status> <message>`;
  - an EXIT trap that always prints `MIGRATION_RESULT status=<s> run=<RUN_ID> mode=<MODE>` and uploads
    `result.json` and `summary.md` to `s3://$ARTIFACT_BUCKET/runs/$RUN_ID/`;
  - checks that every Mod §3 variable is present, exiting 7 if any is missing;
  - `MIGRATE_TEST_MODE`/`MIGRATE_TEST_PASSWORD` handling, refused unless `MIGRATE_TEST_MODE=1`;
  - `timeout "$RUN_TIMEOUT"` wrapping of the mode dispatch;
  - G1: run every tool (flyway, psql, pg_dump, aws) as a **child process** of the PID 1 shell, never with
    `exec`, so an out-of-memory kill of the JVM leaves the shell able to report `status=failed`;
  - a `TERM`/`INT` trap that sends TERM to the current child, sets `status=failed reason=terminated`, and
    exits through the EXIT trap;
  - a `MIGRATION_STARTED run=<RUN_ID> mode=<MODE>` log line at start.
- [X] T020 Add bundle fetch and verification to `runner/migrate`:
  1. `aws s3api head-object --checksum-mode ENABLED` must return a `ChecksumSHA256` equal to
     base64(`BUNDLE_SHA256`);
  2. `get-object` to `/tmp/work/bundle.tgz`;
  3. `sha256sum` must equal `BUNDLE_SHA256`;
  4. list the archive and reject absolute paths, `..`, links, or names other than `V*__*.sql`,
     `R__*.sql` and `*.sql.conf`;
  5. extract.

  Any failure exits 4 with status `bundle_rejected`. Depends on T019.
- [X] T021 [P] Write `runner/lib/destructive.awk`. It strips `--` comments, `/* */` blocks,
  single-quoted strings and dollar-quoted bodies, then reports `file:line:pattern` for every Plan
  §Security destructive pattern, and for `allow` markers (`-- pgaurora:allow-destructive <reason>`). A
  second mode reports transaction control (`BEGIN`, `COMMIT`, `ROLLBACK`, `END`, top-level `SAVEPOINT`)
  and lines starting with `\`.
- [X] T022 Add the scan step to `runner/migrate`. Transaction control or meta-commands in any file exit 2
  with a clear message, in every mode. Destructive findings are collected into `result.json.destructive`.
  In `apply` with `DESTRUCTIVE_GATE=true`, any pending file that has findings and no marker exits 5 with
  status `destructive_blocked`. Depends on T020 and T021.
- [X] T023 Add connection handling to `runner/migrate`:
  - `token()` runs `aws rds generate-db-auth-token --hostname $DB_HOST --port $DB_PORT --username $DB_USER --region $AWS_REGION`
    and is called before each tool;
  - libpq environment: `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, `PGSSLMODE=verify-full`,
    `PGSSLROOTCERT=/etc/ssl/rds-global-bundle.pem`;
  - Flyway environment: `FLYWAY_URL=jdbc:postgresql://$DB_HOST:$DB_PORT/$DB_NAME?sslmode=verify-full&sslrootcert=…`,
    `FLYWAY_USER`, `FLYWAY_PASSWORD`, `FLYWAY_DEFAULT_SCHEMA=$HISTORY_SCHEMA`, `FLYWAY_CREATE_SCHEMAS=false`,
    `FLYWAY_VALIDATE_ON_MIGRATE=true`, `FLYWAY_CLEAN_DISABLED=true`,
    `FLYWAY_PLACEHOLDER_REPLACEMENT=false`, `FLYWAY_POSTGRESQL_TRANSACTIONAL_LOCK=false`,
    `FLYWAY_OUT_OF_ORDER`, and `FLYWAY_BASELINE_ON_MIGRATE`/`FLYWAY_BASELINE_VERSION` when
    `BASELINE_VERSION` is set;
  - `FLYWAY_LOCATIONS=filesystem:/tmp/work/migrations,filesystem:/tmp/work/callbacks`;
  - a generated `/tmp/work/callbacks/afterConnect.sql` containing `SET lock_timeout`,
    `SET statement_timeout` (Res §1.7).

  Depends on T019.
- [X] T024 Add the run lock to `runner/migrate`, using the pattern chosen in spike S3 (T007). A `psql`
  coprocess loops `SELECT pg_try_advisory_lock(hashtext('pgaurora-migrate:' || :'schema'))` every
  5 seconds until it succeeds or `QUEUE_TIMEOUT` passes. On timeout it exits 3 with status
  `lock_timeout`. Release the lock in the EXIT trap.

  Once the lock is held, run the **abandoned-run sweep** (G1, Plan step 5): `UPDATE migration_runs SET status = 'abandoned', ended_at = now() WHERE status = 'running' AND started_at < now() - (RUN_TIMEOUT + 10 min) RETURNING run_id`.
  Emit `MIGRATION_RESULT status=abandoned run=<run_id>` for each returned row. The sweep runs in every
  mode, including the scheduled drift check. Depends on T023 and T025.
- [X] T025 [P] Write `runner/lib/runs.sql`:
  - `CREATE TABLE IF NOT EXISTS :"schema".migration_runs`, with the exact columns of Arch §3;
  - the insert statement (status `running`);
  - the update statement (status, versions, `applied` jsonb, `error` jsonb, `ended_at`).

  Use psql variables only, with no string interpolation of untrusted values.
- [X] T026 Add the `plan` and `validate` modes to `runner/migrate`. Depends on T022, T024 and T025.
  - **plan**: `flyway info -outputType=json` gives the pending list, plus `executeInTransaction=false`
    flags read from `.sql.conf` files, plus the destructive findings, written to `result.json`. Insert
    and update the run row.
  - **validate**: exit 2 with a clear message when `ALLOW_VALIDATE != true`. Otherwise run the pending
    transactional files, in Flyway order, through the S3 validate driver inside one transaction that is
    rolled back. List non-transactional files as `not_validated`, and report the first error's file,
    line and SQLSTATE.
- [X] T027 Add the `apply` mode to `runner/migrate`:
  1. run plan;
  2. apply the destructive gate;
  3. `flyway migrate -outputType=json`, parsing the applied list and `schemaVersion`;
  4. `pg_dump --schema-only --lock-wait-timeout=$LOCK_TIMEOUT -n <each managed schema>` to
     `snapshots/runs/$RUN_ID/schema.sql` and `snapshots/latest.sql`;
  5. update the run row.

  On a Flyway error, record the failing script and SQLSTATE, and set `error.non_transactional` from the
  script's config. Depends on T026.
- [X] T028 Add the `repair` and `drift` modes to `runner/migrate`. Depends on T027.
  - **repair**: `flyway repair -outputType=json`. Record the changed checksums in `applied`, with
    `mode=repair`.
  - **drift**: dump the managed schemas, then `diff -u` against `snapshots/latest.sql`, ignoring the
    pg_dump header comment lines. A difference exits 6 with status `drift` and puts the diff in
    `summary.md`. Exit 7 when no `latest.sql` exists.
- [X] T029 [P] Write `runner/lib/result.jq`, which builds `result.json` (`schema_version: 1`, the run row
  fields, `pending`, `destructive` and `not_validated`). Write the `summary.md` template in
  `runner/migrate`, as a markdown table of versions and statuses plus a collapsed error block, with no row
  data.

### Storage, cluster and task (`modules/schema-migrations/`)

- [X] T030 [P] Write `modules/schema-migrations/storage.tf` (Plan §Data Storage):
  - `aws_s3_bucket.artifacts` (name `local.bucket_name`; `force_destroy` from the resolved default;
    tags `merge(var.tags, var.data_tags)`);
  - `_versioning` (Enabled);
  - `_server_side_encryption_configuration` (aws:kms, `var.kms_key_arn`, `bucket_key_enabled`);
  - `_public_access_block` (all true);
  - `_ownership_controls` (BucketOwnerEnforced);
  - `_lifecycle_configuration`: expire `bundles/` and `runs/` after `bundle_days`, expire noncurrent
    versions after 30 days, abort multipart uploads after 7 days;
  - `_policy`: deny `aws:SecureTransport = false`, deny PutObject without `aws:kms`, deny other KMS key
    IDs.

  Add inline Checkov skips for access logging and replication, with reasons (no access-log bucket is
  owned; the data is regenerable).
- [X] T031 Write `modules/schema-migrations/main.tf`:
  - `aws_ecs_cluster.this` (count when `runner.ecs_cluster_arn == null`, `containerInsights = disabled`);
  - `local.ecs_cluster_arn`;
  - `aws_cloudwatch_log_group.this` (`local.log_group_name`, resolved retention, `kms_key_id = var.kms_key_arn`);
  - `aws_ssm_parameter.config` (`String`, `local.config_parameter_name`, a `jsonencode` of the cluster
    ARN, task family, container name `migrate`, subnet IDs, SG ID, bucket, log group, region and
    `validate_allowed`).

  Depends on T012 and T030.
- [X] T032 Write `modules/schema-migrations/task.tf`:
  - `aws_ecs_task_definition.this` (family `local.base_name`, FARGATE, `awsvpc`, resolved cpu and memory,
    the task and execution roles, `runtime_platform` with `var.runner.cpu_architecture`);
  - container `migrate`:
    - `image = local.image_uri`, `essential`, `readonlyRootFilesystem = true`, `user = "10001"`,
      `stopTimeout = 120` (G1);
    - a `/tmp` task volume mount;
    - the static environment of Mod §3, with timeouts and flags from the resolved locals and
      `MANAGED_SCHEMAS` comma-joined;
    - `awslogs` to the log group with stream prefix `run`;
  - no port mappings and no secrets.

  Add a `#checkov:skip=CKV_AWS_336` only if the read-only root filesystem cannot be kept (it should be
  kept). Depends on T013–T015, T017 and T031.
- [X] T033 Write `modules/schema-migrations/outputs.tf` with every output in Mod §1 Outputs (null-safe
  with `try(…[0]…, null)` when disabled). Depends on T031 and T032.
- [X] T034 [P] Write `runner/test/gen-bulk.sh <count> <pending>` (G3). It generates a deterministic bundle
  of `<count>` small versioned migrations (`CREATE TABLE app.t<n> (id bigint primary key)`, every tenth file
  adding an index, and one `R__` view over the first ten tables), applies the first `<count> - <pending>`
  with Flyway, and leaves `<pending>` unapplied. It prints the bundle path and SHA-256. It is used by T035
  for the timing case and by T061 for the live SLO measurement.
- [X] T035 Runner tests: write `runner/test/migrate.bats` and `runner/test/run.sh`. The script starts
  `compose.yaml` and runs the image with `MIGRATE_TEST_MODE=1`, a local MinIO or a filesystem-backed S3
  stub (decided in S1), and fixture bundles under `runner/test/fixtures/`. It covers every case in Mod §3
  "Runner tests", the run lock, and a failing `CREATE INDEX CONCURRENTLY` reported with
  `non_transactional = true`. It also covers G1 and G3:
  - `kill -9` of the Flyway child mid-run still gives `status=failed`;
  - `docker stop` (SIGTERM) gives `status=failed reason=terminated`;
  - a `running` row older than the threshold is marked `abandoned` by the next run, with a
    `MIGRATION_RESULT status=abandoned` line;
  - a timing case using `gen-bulk.sh 500 20`, where `plan` + `validate` must finish within 10 minutes of
    runner time (spec Performance NFR). Record the measured times in `runner/README.md`.

  Depends on T019–T029 and T034.
  _Done as `run.sh` only (no bats: it is not installed locally, and `run.sh` asserts each case itself);
  61 checks pass with Apple `container` against `postgres:17-alpine`._
- [X] T036 Compute and data checkpoint:
  1. `terraform -chdir=modules/schema-migrations validate`;
  2. shellcheck on `runner/migrate`;
  3. hadolint on `runner/Dockerfile`;
  4. `runner/test/run.sh`, which must be all green.

**Checkpoint**: the submodule validates, and the image passes every runner test locally against
PostgreSQL 17.

---

## Phase 4: Application Tier (Observability & Workflows)

**Purpose**: the failure alarm and drift schedule, the shared workflow, the image release pipeline and
the caller example.

- [X] T037 [P] Write `modules/schema-migrations/monitoring.tf`:
  - `aws_cloudwatch_log_metric_filter.failed` on the log group, matching
    `MIGRATION_RESULT status=` with `failed`, `lock_timeout`, `bundle_rejected`, `destructive_blocked` or
    `abandoned` (G1), as one filter per status or a space-delimited pattern, emitting
    `PgAurora/SchemaMigrations` `RunFailures` with dimension `Instance`;
  - `aws_cloudwatch_metric_alarm.failed` (`Sum >= 1` over 300 seconds, `treat_missing_data = notBreaching`,
    alarm actions `[var.alarms.sns_topic_arn]`), with count on the resolved alarms flag and a precondition
    that the topic is non-empty;
  - `aws_scheduler_schedule.drift` (count when `drift_check.schedule != null`): ECS target on the
    cluster, the task definition ARN without revision, Fargate with network configuration and no public
    IP, overrides `MODE=drift` and `RUN_ID=sched-<aws.scheduler.scheduled-time>`, and the scheduler role.
- [X] T038 [P] Write `.github/workflows/schema-migrations.yml` (Mod §2):
  - `on.workflow_call` with the exact inputs and outputs, and a single job `migrate` with
    `environment: ${{ inputs.environment }}`, `timeout-minutes: ${{ inputs.timeout-minutes }}` and the
    concurrency group;
  - permissions `id-token: write`, `contents: read`, `pull-requests: write`;
  - every action pinned by full SHA, with a version comment.

  Steps:
  1. checkout, unless `bundle-artifact` is set;
  2. configure-aws-credentials;
  3. read the SSM parameter;
  4. build the deterministic bundle (`tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -czf`)
     or download the artifact, and check the layout;
  5. `put-object --checksum-sha256`;
  6. a run-task helper (shell function) passing environment overrides, network configuration from the
     parameter and `--enable-execute-command` off;
  7. a polling loop with `describe-tasks` every 10 seconds, and `stop-task` after
     `timeout-minutes - 5`;
  8. fetch `result.json` and `summary.md`, append them to `$GITHUB_STEP_SUMMARY`, and create or update
     the marked PR comment with `gh api` when `comment-on-pr` and `github.event_name == 'pull_request'`;
  9. set the outputs, and exit non-zero when status is not `ok`.

  `plan-validate` and `plan-apply` run two tasks in sequence. No `${{ }}` expression is used inside
  `run:` scripts; values pass through `env:` (zizmor injection rule).
- [X] T039 [P] Write `.github/workflows/runner-image.yml` (Mod §4 CI). It triggers on `push` to
  `release-please--branches--main` with path filters for `modules/schema-migrations/runner/**` and
  `.release-please-manifest.json`, and on `workflow_dispatch`. It has permissions `id-token: write` and
  `contents: write`. Steps:
  1. read the version from `.release-please-manifest.json`;
  2. set up QEMU and buildx;
  3. build `linux/arm64,linux/amd64` with `--provenance=true --sbom=true`;
  4. scan with Trivy (fail on HIGH and CRITICAL; ignore unfixed);
  5. check the size;
  6. configure-aws-credentials in us-east-1 with `secrets.ECR_PUBLIC_PUSH_ROLE_ARN`;
  7. log in to ECR Public;
  8. push `v<version>`;
  9. cosign keyless sign by digest;
  10. `sed` the digest into `modules/schema-migrations/locals.tf`, and commit and push it to the release
      PR branch with `[skip ci]`.
- [X] T040 [P] Write `examples/schema-migrations/caller-workflow.yml`, the caller contract in Mod §2:
  - `on: pull_request` (paths `db/migrations/**`) runs job `validate`, which uses the reusable workflow
    at `@v0.0.0`, marked "pin to your module release", with `environment: development` and
    `mode: plan-validate`;
  - `on: push` to main runs job `bundle` (build and upload the artifact), then jobs `development`, `uat`
    and `production`, each `needs:` on the previous one, with `mode: plan-apply`, the bundle artifact, and
    `vars.MIGRATIONS_ROLE_ARN`, `vars.MIGRATIONS_CONFIG_PARAMETER` and `vars.AWS_REGION`;
  - add a comment forbidding `pull_request_target`.
- [X] T041 Application checkpoint:
  1. `terraform -chdir=modules/schema-migrations validate`;
  2. `actionlint .github/workflows/schema-migrations.yml .github/workflows/runner-image.yml examples/schema-migrations/caller-workflow.yml`;
  3. `zizmor .github/workflows/`, with no findings above low.

**Checkpoint**: the alarm, the schedule and all three workflow files validate and lint clean.

---

## Phase 5: Companion Submodules (Principle X)

**Purpose**: the deployer permissions and the cost estimate, in the same change as the resources.

- [X] T042 [P] Update the deployer in `modules/deployer/variables.tf` and a new
  `modules/deployer/schema-migrations.tf` (Mod §4):
  - add `schema_migrations_enabled` (bool, default false);
  - add `data.aws_iam_policy_document.schema_migrations` (count on the flag), with statements scoped by
    `${var.name_prefix}-*-migrate*` names, `/aws/rds/cluster/*/schema-migrations/*` log groups and
    `/${var.name_prefix}/schema-migrations/*` parameters, covering the ECS cluster and task definition,
    the S3 bucket configuration, IAM roles and policies (`iam:PassRole` limited to `ecs-tasks`,
    `scheduler` and `ecr`), EC2 SG rules (conditioned on the VPC, as in the existing network policy),
    the ECR pull-through rule and creation template, SSM, CloudWatch Logs, metric filters and alarms,
    and the Scheduler;
  - add it to the managed policy set in `modules/deployer/main.tf` the way `cdc.tf` documents are added.

  Generate or cross-check the action list with the deppolicy MCP (`get_resource_permissions` for every
  resource type in Mod §1 Resources).
- [X] T043 [P] Update cost estimation in `modules/cost-estimation/variables.tf`, `main.tf`, `locals.tf`
  and `outputs.tf`:
  - add inputs `s3_storage_gb`, `ecr_storage_gb` and `scheduler_invocations` (default 0, with
    validation ≥ 0);
  - add `aws_pricing_product` data sources for S3 Standard `TimedStorage-ByteHrs` and ECR
    `TimedStorage-ByteHrs`, counted only when the input is above 0;
  - add line items to `cost_breakdown`.

  Validate the pricing filters in every region the root module supports, using the
  `generate-cost-estimation-module` skill and the AWS MCP `run_script` Pricing API. A filter must return
  exactly one product.
- [X] T044 Write `modules/schema-migrations/cost.tf`. Add `module "cost_estimation" { source = "../cost-estimation" }`
  with the Mod §4 assumptions:
  - `fargate_vcpu_hours = runs × minutes / 60 × cpu / 1024`;
  - `fargate_memory_gb_hours` worked out the same way;
  - `ecr_storage_gb = 0.3`, `s3_storage_gb = 0.1`, `cloudwatch_log_ingestion_gb = 0.02`;
  - `cloudwatch_alarm_count = alarms ? 1 : 0`.

  Expose them through a new optional `cost_assumptions` variable (`runs_per_month = 30`,
  `minutes_per_run = 10`), add it to `variables.tf`, and add the `monthly_cost_estimate` and
  `cost_breakdown` outputs. Depends on T043.
- [X] T045 Companion checkpoint:
  1. `terraform validate` in `modules/deployer`, `modules/cost-estimation` and
     `modules/schema-migrations`;
  2. a plan of `modules/cost-estimation` with only the new inputs set (needs an AWS session for pricing).
     It must itemize S3 and ECR lines and total under USD 2 for the defaults.

**Checkpoint**: deployer and cost estimation cover every new resource and cost line.

---

## Phase 6: Examples & Tests

**Purpose**: the examples, fixtures and automated tests that Principle IX requires.

- [X] T046 [P] Write `examples/schema-migrations/main.tf`, `variables.tf`, `outputs.tf` and `versions.tf`:
  - the root module, with `users_config.app_users.schema_migrator = { auth = "iam", access = "read_write", schemas = ["schema_migrations", "app"] }`
    and a read-only `reporting` human user;
  - `module "migrations" { source = "../../modules/schema-migrations" }`, wired from root outputs as in
    QS §3, with `pipeline_identity` using placeholder `repo:example-org/example-app:…` subjects and a
    variable `oidc_provider_arn` (the test passes a fake ARN);
  - outputs `pipeline_role_arn`, `config_parameter_name` and `monthly_cost_estimate`.

  Contains no real account IDs.
- [X] T047 [P] Write the sample migrations under `examples/schema-migrations/migrations/`:
  - `V1__create_app_orders.sql`;
  - `V2__add_orders_status_idx.sql` (`CREATE INDEX CONCURRENTLY`) with
    `V2__add_orders_status_idx.sql.conf` (`executeInTransaction=false`);
  - `R__app_orders_summary_view.sql` (`CREATE OR REPLACE VIEW`);
  - `V3__drop_legacy_column.sql`, containing `ALTER TABLE … DROP COLUMN` with a
    `-- pgaurora:allow-destructive legacy column unused since v2` marker.
- [X] T048 [P] Add the submodule to `examples/complete/main.tf` and `examples/complete/outputs.tf`, with a
  `schema_migrator` user, environment Production, and a drift schedule `rate(1 day)`.
- [X] T049 [P] Create the fixtures `test/fixtures/schema-migrations-defaults/`, `-production/`, `-trust/`,
  `-role-only/` and `-existing-ecs/`. Each has `main.tf`, `variables.tf` and `versions.tf`, and calls the
  submodule standalone with literal fake values (cluster ID, endpoint, SG and subnet IDs, KMS ARN, a
  connect ARN ending in `/schema_migrator`). This follows the pattern in
  `test/fixtures/cdc-debezium-standalone`.
- [X] T050 [P] Write `tests/schema_migrations.tftest.hcl`: `mock_provider "aws"` runs against
  `modules/schema-migrations` with `command = plan`, asserting the Arch §7 defaults for Development and
  Production, `enabled = false` giving zero resources, and each `expect_failures` validation in T002.
  No ephemeral resources are used (see the bd memory about mock providers).
- [X] T051 Write `test/schema_migrations_test.go` with the tests in Mod §1 Testing:
  `TestSchemaMigrationsDefaults`, `Enhanced`, `Trust`, `RoleOnly`, `ExistingCluster`, `Disabled`,
  `TestTerraformSchemaMigrationsExample` (plans `examples/schema-migrations`) and `TestRootUnchanged`.
  Use the existing `planDir` and `assertNoSecrets` helpers. Assert:
  - no SQL text and no `PGPASSWORD`/`FLYWAY_PASSWORD` values appear in the plan;
  - the trust policy contains `job_workflow_ref`;
  - the Deny on `ecs:enable-execute-command` is present.

  For `TestRootUnchanged`, compare the `examples/defaults` and `examples/complete` resource addresses with
  `test/testdata/root-baseline-*.txt` (from T010). Ignore the submodule's own addresses in `complete`,
  because T048 adds them on purpose. Depends on T046, T048 and T049.
- [X] T052 Update the `Makefile`:
  - add `test-schema-migrations` (`go test -run SchemaMigrations ./test/...`) and `test-runner`
    (`modules/schema-migrations/runner/test/run.sh`);
  - add `examples/schema-migrations` to `check`, `plan-examples` and `resource-count`;
  - add the image lints (`hadolint`, `shellcheck`) to `lint`.
- [X] T053 Update `.github/workflows/terraform-ci.yml`:
  - add a `workflows-lint` job (actionlint, zizmor);
  - add a `runner` job (hadolint, shellcheck, `make test-runner` on `ubuntu-latest` with Docker);
  - make sure the existing Checkov and validate steps cover `modules/schema-migrations` and
    `examples/schema-migrations`.
- [X] T054 Examples and tests checkpoint: `make check && make test-unit && make test-schema-migrations && make test-runner`.
  All green, and `examples/defaults` shows no diff against the pre-change baseline (FR-001).

**Checkpoint**: every example plans, every test passes, and the root plan is unchanged.

---

## Phase 7: Polish & Cross-Cutting Concerns

- [X] T055 [P] Write `modules/schema-migrations/README.md`:
  - the terraform-docs block;
  - usage that wires root outputs as in QS §3;
  - migration file conventions (`V`, `R__`, `.sql.conf`);
  - the ownership caveat and the one-off `ALTER … OWNER TO` statement;
  - the destructive marker;
  - repair;
  - forward-only rollback and the point-in-time restore runbook;
  - the failed concurrent-index runbook;
  - the expand/contract pattern;
  - required network reachability and the first-pull egress note;
  - the log group naming side effect (Res §1.10);
  - the PostgreSQL major version note for pg_dump;
  - environment defaults (Arch §7).
- [X] T056 [P] Update the root `README.md`:
  - add a "Schema migrations" section pointing to the submodule and the reusable workflow, stating that
    the root module is unchanged and how to declare `schema_migrator`;
  - add `examples/schema-migrations` to the examples list;
  - add a sentence to the "Initial SQL setup" section steering schema changes to migrations.
- [X] T057 [P] Update `modules/deployer/README.md` and `modules/cost-estimation/README.md` for the new
  inputs, and the documented assumptions.
- [X] T058 [P] Update `AGENTS.md`, the Components section, with `modules/schema-migrations`, the runner
  image and the reusable workflow. Mirror substantive edits into `CLAUDE.md`, as the Beads note
  requires.
- [X] T059 Run `make docs`, then `make pre-commit`: fmt, validate, TFLint and terraform-docs across every
  module and example. Fix every finding.
- [X] T060 Run `checkov --framework terraform -d . --skip-check CKV_AWS_144 --quiet`. Confirm that the
  only skips in `modules/schema-migrations` are the documented inline ones (CKV_AWS_382, plus bucket
  logging and replication).
  _0 failures. Inline skips, each with a reason: CKV_AWS_382 (open 443 without `api_egress`), CKV_AWS_18
  and CKV2_AWS_62 (bucket logging and events), CKV_AWS_144 (replication), CKV_AWS_65 (Container Insights),
  CKV_AWS_338 (log retention under a year in Baseline), CKV2_AWS_34 (String parameter, no secrets),
  CKV_AWS_297 (scheduler input), CKV2_AWS_5 (SG attached at run-task) and CKV_AWS_358 (checkov misreads
  module-variable list values)._
- [ ] T061 **Sandbox drill (needs the user's explicit approval before any `terraform apply` or
  `destroy`)**. Using the QS §2–§5 validation table, apply `examples/schema-migrations` in a sandbox
  account as Development, then re-plan as Production. Then:
  1. publish a pre-release runner image to the sandbox's ECR Public;
  2. run the caller workflow from a sandbox repository;
  3. record the timings against the spec SLOs in `specs/003-schema-migrations/quickstart.md` under a
     "Drill results" heading: first statement within 3 minutes, and plan and validate of the
     `gen-bulk.sh 500 20` bundle (T034) within 10 minutes;
  4. **privilege checks (G2)**: run migrations attempting each of the following, and confirm each one fails
     with a permission error and is recorded as `status=failed`:
     - `CREATE ROLE x`;
     - `ALTER ROLE schema_migrator CREATEROLE`;
     - `GRANT … TO` another user on an object the migrator does not own;
     - `ALTER DEFAULT PRIVILEGES FOR ROLE postgres …`;
     - `CREATE EXTENSION` of an extension not on the allowlist;
     - `CREATE TABLE` in a schema outside the migrator's `schemas`.

     Then confirm that a read-write and a read-only app user can use a table the migrator created
     (FR-019);
  5. destroy afterwards.
- [ ] T062 Close out:
  - mark the spec Success Criteria items verified in `specs/003-schema-migrations/spec.md` (Status: Implemented);
  - update `specs/003-schema-migrations/checklists/requirements.md` notes;
  - file beads for any remaining gaps;
  - confirm that the Iceberg follow-up bead `pgaurora-aqbx` references this feature's runner protocol.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1**: T001 → T002 → T003 in sequence (locals read the variables). T004 can run alongside. T005,
  T006 and T007 depend on T004 and run in parallel. T008 is independent and needs a sandbox and approval.
  T009 (image bootstrap, needs approval) depends on T005 and feeds the digest into T003. T010 (root
  baseline) must run first, before any repository change lands, and is independent of everything else.
  T011 needs T003, T005–T007, T009 and T010.
- **Phase 2**: depends on T011. T012, T013, T014 and T017 are [P]. They are different files, except that
  T013 and T014 both edit `iam.tf` and should be written as separate blocks in one session or in sequence.
  T015 needs T013 and T014, and T016 needs T015. T018 comes last.
- **Phase 3**:
  - **Runner track**: T019 → T020 and T023 → T022 (needs T021) and T024 → T026 (needs T025) → T027 →
    T028. T024 also needs T025 (the sweep statement). T029 can come at any time after T019. T034 (bulk
    generator) can come at any time after T006. T035 comes after the whole runner track and T034.
  - **Terraform track**: T030 → T031 → T032 → T033. It needs Phase 2.
  - The two tracks run in parallel. T036 needs both.
- **Phase 4**: depends on T036. T037–T040 are all [P]. T041 comes last.
- **Phase 5**: depends on Phase 4, so the resource set is final. T042 and T043 are [P]. T044 needs T043.
  T045 comes last.
- **Phase 6**: depends on Phase 5. T046–T050 are [P]. T051 needs T046, T048 and T049. T052 and T053
  follow, then T054.
- **Phase 7**: depends on T054. T055–T058 are [P], then T059 → T060 → T061 (approval) → T062.

### Dependency Graph

```text
T010 (baseline, first) ───────────────────────┐
T001 → T002 → T003 ───────────────────────────┤
T004 ─┬─ T005 ─┬─ T009 (approval) → T003 ─────┤
      │        └──────────────────────────────┤
      ├─ T006 ────────────────────────────── T011
      └─ T007 ────────────────────────────────┤
T008 (sandbox, approval; informs T038/T040)   │
T011 → {T012, T013, T014, T017} → T015 → T016 → T018
T018 → T030 → T031 → T032 → T033 ─────────────────────────┐
T011 → T019 ─┬─ T020 ─┐                                   │
             ├─ T023 → T024 ─┐                            │
T021 ────────┴─ T022 ────────┼─ T026 → T027 → T028 ─ T035 ┼─ T036
T025 ────────────────────────┘      T034 ─────── T029 ───┘
T036 → {T037, T038, T039, T040} → T041 → {T042, T043 → T044} → T045
T045 → {T046, T047, T048, T049, T050} → T051 → T052 → T053 → T054
T054 → {T055, T056, T057, T058} → T059 → T060 → T061 → T062
```

### Parallel Opportunities

- **Phase 1**: spikes S1–S3 (T005–T007), alongside T001 → T003. S4 (T008) whenever a sandbox is available.
  T009 runs once T005 has produced a working image.
- **Phase 2**: the SG, the image cache and the two independent roles (T012, T013, T014, T017).
- **Phase 3**: the runner shell track (T019–T029, T035) and the Terraform track (T030–T033) are fully
  independent. Inside the runner track, T021, T025, T029 and T034 are standalone files.
- **Phase 4**: monitoring, the reusable workflow, the image pipeline and the caller example (T037–T040).
- **Phase 5**: deployer and cost estimation (T042, T043).
- **Phase 6**: the examples, sample migrations, fixtures and mock tests (T046–T050).
- **Phase 7**: the four documentation tasks (T055–T058).

### Validation Checkpoints

| After | Command | Pass condition |
|---|---|---|
| Phase 1 (T011) | `terraform -chdir=modules/schema-migrations init -backend=false && terraform … validate`; spike notes; `test/testdata/root-baseline-*.txt` exist | The contract is valid; the image is under 300 MB on both architectures; Flyway and psql behave as assumed; the bootstrap image is published and its digest pinned |
| Phase 2 (T018) | fmt, validate, tflint and checkov on the submodule | No unexplained findings; no `*` resources beyond the ECR auth token |
| Phase 3 (T036) | validate; shellcheck; hadolint; `runner/test/run.sh` | Every runner case is green against PostgreSQL 17 |
| Phase 4 (T041) | validate; actionlint; zizmor | All clean |
| Phase 5 (T045) | validate the companions; plan cost estimation with pricing | S3 and ECR lines itemized; default total under USD 2 |
| Phase 6 (T054) | `make check && make test-unit && make test-schema-migrations && make test-runner` | All green; root `examples/defaults` unchanged |
| Phase 7 (T059–T061) | `make pre-commit`; Checkov; sandbox drill (with approval) | Only documented skips; the drill meets the spec SLOs |

### Environment Order

Examples and fixtures default to Development. The sandbox drill (T061) runs in this order:

1. Development, with PR `plan-validate`, then merge `plan-apply`;
2. UAT, with the destructive gate on;
3. Production, with validate refused, an approval gate, and the alarm on.

MissionCritical is checked by plan only, through `tests/schema_migrations.tftest.hcl`.

## Implementation Strategy

1. **Spikes first (Phase 1)**. S1 decides whether the image fits the budget, and S2 and S3 decide the
   validate driver. If S4 shows that environment reviewers do not apply through the reusable workflow,
   stop for the user's decision before T038.
2. **MVP increment**: Phases 1–3, plus T037 (alarm) and a minimal T038 (`plan` and `apply` only), plus
   T046, T049 and T051. That gives a working submodule and workflow for a single environment.
3. **Second increment**: validate, repair and drift modes, the PR comment, the promotion example
   (T040), and the image pipeline (T039).
4. **Close out** with the companions (Phase 5), the remaining tests (Phase 6) and the docs and drill
   (Phase 7). The submodule ships as a MINOR release, because the root contract does not change.

## Notes

- `[P]` tasks touch different files and have no data dependency on each other within the phase.
- Never commit spike scripts, sandbox state or test credentials. Keep spike scripts in the session
  scratchpad.
- `terraform apply` and `terraform destroy` against any account need the user's explicit approval
  (T008 sandbox repo, T009 ECR Public bootstrap, T061 drill).
- Commit after each phase checkpoint only when the user asks.
- When this file is loaded into beads (the `iac-tasks-to-beads` skill), each phase becomes a feature under
  one epic, and each phase blocks the next.
