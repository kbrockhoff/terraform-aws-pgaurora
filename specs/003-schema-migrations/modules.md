# Module Specifications: GitOps Database Schema Migrations

**Feature**: `003-schema-migrations` | **Date**: 2026-12-29 | **Plan**: [plan.md](./plan.md)

There are five interfaces:

1. the public submodule `modules/schema-migrations`;
2. the reusable workflow `.github/workflows/schema-migrations.yml`;
3. the runner image contract (environment variables, files, exit codes);
4. companion updates to `modules/deployer` and `modules/cost-estimation`;
5. no change to the root module (FR-001). Its existing inputs and outputs are what the consumer uses.

The submodule takes the template's common inputs (`enabled`, `name_prefix`, `tags`, `data_tags`,
`environment_type`) and applies the module metadata tags.

## Dependency Graph

```text
root module (unchanged)
 ├─ users_config.app_users.schema_migrator  (consumer declares: iam, read_write, schemas)
 └─ outputs: cluster_id, writer_endpoint, port, database_name, security_group_id, subnet_ids, vpc_id,
             kms_key_arn, alarm_topic_arn, app_user_connect_arns
        │
        ▼ (consumer wires outputs)
modules/schema-migrations  (one instance per database per environment)
 ├─ uses modules/cost-estimation (internal call, for monthly_cost_estimate)
 └─ outputs: pipeline_role_arn, config_parameter_name, …
        │
        ▼ (consumer puts role ARN + parameter name in GitHub environment variables)
.github/workflows/schema-migrations.yml (called from app repos)
        │
        ▼ ecs:RunTask
runner image (public.ecr.aws/<alias>/pgaurora-migrator:<module version>)
```

The submodule depends on the root module only through outputs. There is no cycle: the cluster ingress
rule is a resource in the submodule that references the root's `security_group_id`.

## 1. `modules/schema-migrations` (public)

### Inputs

| Variable | Type | Default | Validation / notes |
|---|---|---|---|
| `enabled` | bool | `true` | |
| `name_prefix` | string | required | Same regex as the root (2–24 chars) |
| `tags`, `data_tags` | map(string) | `{}` | `data_tags` applies to the bucket |
| `environment_type` | string | `"Development"` | One of the seven types |
| `instance_name` | string | `"default"` | `^[a-z][a-z0-9-]{0,14}[a-z0-9]$`. Unique per cluster (FR-003). Names resources `<name_prefix>-<instance_name>-migrate`. |
| `database` | object | required | See below |
| `network` | object `{vpc_id, subnet_ids, api_egress = {prefix_list_ids = [], cidr_blocks = []}}` | required | At least one subnet. At least two for UAT and above (precondition). `api_egress` entries must be `pl-` IDs or valid IPv4 CIDRs, with `0.0.0.0/0` rejected. When both lists are empty, HTTPS egress is open. |
| `cluster_ingress` | bool | `true` | Adds the ingress rule from the runner SG to `database.security_group_id` |
| `kms_key_arn` | string | required | `^arn:aws[a-z-]*:kms:` |
| `history_schema` | string | `"schema_migrations"` | Identifier regex. It must be one of the migrator's schemas in the root (README). |
| `managed_schemas` | list(string) | `["public"]` | Identifier regex, non-empty. Used for `pg_dump -n` and the README ownership check. |
| `pipeline_identity` | object | required | See below |
| `runner` | object | `{}` | See below |
| `execution` | object | `{}` | Null values take the environment defaults (architecture §7) |
| `retention` | object `{log_days, bundle_days, extended = false}` | `{}` | `log_days` must be a valid CloudWatch retention value. `bundle_days` from 1 to 3650. |
| `alarms` | object `{enabled, sns_topic_arn = ""}` | `{}` | `enabled = null` takes the environment default. A topic is required when enabled (precondition). |
| `drift_check` | object `{schedule = null}` | `{}` | `rate(…)` or `cron(…)` when set |
| `cost_assumptions` | object `{runs_per_month = 30, minutes_per_run = 10}` | `{}` | Both ≥ 0. They feed only the cost estimate. |
| `artifact_bucket` | object `{name = null, force_destroy = null}` | `{}` | The default name is `<name_prefix>-<instance>-migrate-<account>-<region>`, using the account-regional namespace |

**`database`**:

| Attribute | Type | Source (root output) |
|---|---|---|
| `cluster_id` | string | `cluster_id` (log group path) |
| `writer_endpoint` | string | `writer_endpoint` |
| `port` | number | `port` (default 5432) |
| `database_name` | string | `database_name` |
| `security_group_id` | string | `security_group_id` |
| `migrator_username` | string, default `"schema_migrator"` | the user key in `users_config` |
| `migrator_connect_arn` | string | `app_user_connect_arns["schema_migrator"]`. Must match `^arn:aws[a-z-]*:rds-db:.+:dbuser:.+/<migrator_username>$`. |

**`pipeline_identity`**:

| Attribute | Type | Default | Notes |
|---|---|---|---|
| `create_role` | bool | `true` | `false` outputs `pipeline_policy_json` only |
| `oidc_provider_arn` | string | required when `create_role` | `…:oidc-provider/token.actions.githubusercontent.com` |
| `subjects` | list(string) | required | Each item must match `^repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.*-]+:.+$`. `*` alone is rejected, and so is a wildcard in the owner part. |
| `workflow_refs` | list(string) | `["kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@refs/tags/v*"]` | `job_workflow_ref` condition. Set `[]` to drop the condition, which is not recommended and is documented. |
| `repository_ids` | list(string) | `[]` | Optional `repository_id` condition (immutable IDs) |
| `max_session_duration` | number | `3600` | 3600–43200. It must cover `run_timeout` plus polling. |

**`runner`**:

| Attribute | Type | Default | Notes |
|---|---|---|---|
| `image_uri` | string | null, which means the pinned module image through the pull-through cache | Full URI with `@sha256:` digest, for a mirror |
| `cpu` / `memory` | number | `512` / `1024` | Valid Fargate pairs, up to 4096 / 8192 |
| `cpu_architecture` | string | `"ARM64"` | `ARM64` or `X86_64` |
| `ecs_cluster_arn` | string | null (create) | An existing cluster |
| `create_pull_through_cache_rule` | bool | `true` | `false` requires `repository_prefix` |
| `repository_prefix` | string | `<name_prefix>-<instance>-ecrpublic` | |

**`execution`**: `lock_timeout` (string such as `"5s"`), `statement_timeout`, `queue_timeout`,
`run_timeout`, `allow_validate`, `destructive_gate`, `out_of_order` (default false) and `baseline_version`
(string, default null). Durations must match `^[0-9]+(ms|s|min|h)$`. `lock_timeout` must be shorter than
`statement_timeout` (precondition).

### Outputs

| Output | Description |
|---|---|
| `pipeline_role_arn` | Role for `configure-aws-credentials` (null when `create_role = false`) |
| `pipeline_policy_json` | Pipeline permissions as JSON, for attaching to an existing role |
| `config_parameter_name` | SSM parameter the workflow reads (`config-parameter` input) |
| `artifact_bucket_name` | Bucket for bundles, results and snapshots |
| `ecs_cluster_arn`, `task_definition_family`, `task_definition_arn` | Runner identifiers |
| `security_group_id` | Runner SG |
| `log_group_name` | `/aws/rds/cluster/<id>/schema-migrations/<instance>` |
| `image_uri` | The image the task runs |
| `monthly_cost_estimate`, `cost_breakdown` | From the internal cost-estimation call |

### Resources

| File | Resources |
|---|---|
| `main.tf` | `aws_ecs_cluster` (count when not supplied), `aws_cloudwatch_log_group`, `aws_ssm_parameter` (String, JSON) |
| `task.tf` | `aws_ecs_task_definition` |
| `storage.tf` | `aws_s3_bucket`, `_versioning`, `_server_side_encryption_configuration`, `_public_access_block`, `_ownership_controls`, `_lifecycle_configuration`, `_policy` |
| `network.tf` | `aws_security_group`; an egress rule to the cluster; HTTPS egress rules (`for_each` over `api_egress` prefix lists and CIDRs, or one open rule when both are empty); `aws_vpc_security_group_ingress_rule` (cluster) |
| `image.tf` | `aws_ecr_pull_through_cache_rule` (`public.ecr.aws`), `aws_ecr_repository_creation_template`, creation role |
| `iam.tf` | execution, task, pipeline and scheduler roles with inline policies (`aws_iam_policy_document`) |
| `monitoring.tf` | `aws_cloudwatch_log_metric_filter` (`MIGRATION_RESULT status=failed`, plus `lock_timeout`, `bundle_rejected`, `destructive_blocked` and `abandoned`), `aws_cloudwatch_metric_alarm`, `aws_scheduler_schedule` (drift, optional) |
| `cost.tf` | `module "cost_estimation" { source = "../cost-estimation" … }`, sized by `cost_assumptions` |

### Preconditions (on resources, so plans fail early)

- `alarms` resolves to enabled ⇒ `sns_topic_arn != ""`.
- Enhanced tier ⇒ `length(network.subnet_ids) >= 2`.
- `lock_timeout` < `statement_timeout` < `run_timeout`.
- `pipeline_identity.create_role` ⇒ `oidc_provider_arn` and at least one subject are set.
- `max_session_duration` ≥ `run_timeout` + 10 minutes.

### Testing (plan-only, Terratest)

| Test | Fixture | Asserts |
|---|---|---|
| `TestSchemaMigrationsDefaults` | `test/fixtures/schema-migrations-defaults` | Development defaults. No alarm, validate allowed, gate off, 7-day logs. Task is ARM64 512/1024. The bucket is encrypted with the passed key. No plaintext SQL in the plan. |
| `TestSchemaMigrationsEnhanced` | `…-production` | Gate on, validate off, alarm on and routed to the topic, `force_destroy = false`, 90-day logs |
| `TestSchemaMigrationsTrust` | `…-trust` | The trust policy has `aud`, `sub` and `job_workflow_ref` conditions. A bare `*` subject fails validation. |
| `TestSchemaMigrationsRoleOnly` | `…-role-only` | No IAM role. `pipeline_policy_json` is set. |
| `TestSchemaMigrationsExistingCluster` | `…-existing-ecs` | No `aws_ecs_cluster` is created |
| `TestSchemaMigrationsDisabled` | defaults with `enabled = false` | No resources |
| `TestSchemaMigrationsValidation` | table-driven | Bad instance name, schema names, durations, subjects and subnet count fail with the documented messages |
| `TestRootUnchanged` | existing `defaults` / `complete` | The root plan resource set equals the baseline (FR-001) |

## 2. Reusable workflow `.github/workflows/schema-migrations.yml`

```text
on: workflow_call
inputs:
  environment        (string, required)   GitHub environment the job runs in (approval gate)
  aws-region         (string, required)
  role-arn           (string, required)   submodule output pipeline_role_arn
  config-parameter   (string, required)   submodule output config_parameter_name
  mode               (string, required)   plan | validate | apply | plan-validate | plan-apply | repair | drift
  migrations-path    (string, default "db/migrations")
  bundle-artifact    (string, default "") name of an actions artifact holding bundle.tgz (+ .sha256);
                                          when empty, the bundle is built from migrations-path
  comment-on-pr      (boolean, default true)
  timeout-minutes    (number, default 75)
outputs: status, version-before, version-after, result-uri, bundle-sha256
permissions (requested): id-token: write, contents: read, pull-requests: write (comment only)
concurrency: group = schema-migrations-${{ inputs.config-parameter }}, cancel-in-progress = false
```

Steps:

1. Checkout, unless `bundle-artifact` is set.
2. `aws-actions/configure-aws-credentials`, pinned by SHA, with OIDC and a session of
   `timeout-minutes` + 10.
3. Read the parameter.
4. Build or download the bundle. Check the bundle's layout: only `V*__*.sql`, `R__*.sql` and
   `*.sql.conf`, with no subdirectories outside `migrations-path`.
5. Upload with a SHA-256 checksum.
6. Run the task with environment overrides, wait in a polling loop, and stop the task on timeout.
7. Download `result.json` and `summary.md`. Write the job summary, and add or update the PR comment
   (marker `<!-- pgaurora-schema-migrations:<config-parameter> -->`).
8. Set the outputs, and fail on any non-ok status.

The workflow uses no third-party actions beyond `actions/checkout`, `actions/upload-artifact`,
`actions/download-artifact` and `aws-actions/configure-aws-credentials`, all pinned by SHA.
`actionlint` and `zizmor` run in CI.

**Caller contract** (`examples/schema-migrations/caller-workflow.yml`):
- PR: `plan-validate` against `development`.
- `main`: a `bundle` job, then `plan-apply` for `development`, then `uat`, then `production`. Each job has
  `needs:` on the previous one.
- `role-arn` and `config-parameter` are stored as **GitHub environment variables** (`vars`), not secrets,
  because they are not sensitive.

## 3. Runner image contract

| Variable | Set by | Meaning |
|---|---|---|
| `MODE` | override | `plan`, `validate`, `apply`, `repair` or `drift`. The workflow runs combined modes as two tasks. |
| `BUNDLE_KEY`, `BUNDLE_SHA256` | override | S3 key and hex digest |
| `GIT_COMMIT`, `RUN_ID`, `RUN_URL`, `ACTOR` | override | Provenance |
| `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `AWS_REGION` | task definition | Connection |
| `HISTORY_SCHEMA`, `MANAGED_SCHEMAS` | task definition | Comma-separated |
| `LOCK_TIMEOUT`, `STATEMENT_TIMEOUT`, `QUEUE_TIMEOUT`, `RUN_TIMEOUT` | task definition | |
| `ALLOW_VALIDATE`, `DESTRUCTIVE_GATE`, `OUT_OF_ORDER`, `BASELINE_VERSION` | task definition | |
| `ARTIFACT_BUCKET`, `INSTANCE_NAME` | task definition | |
| `MIGRATE_TEST_PASSWORD` | test only | Skips IAM token generation. Refused unless `MIGRATE_TEST_MODE=1`, which the task definition never sets. |

**Exit codes**: 0 ok · 2 failed · 3 lock timeout · 4 bundle rejected · 5 destructive blocked · 6 drift ·
7 configuration error.

**Files written**: `runs/<RUN_ID>/result.json`, `runs/<RUN_ID>/summary.md`,
`snapshots/runs/<RUN_ID>/schema.sql` and `snapshots/latest.sql` (apply only).

**Runner tests** (`make test-runner`: docker compose with `postgres:17` and the image under test, plus
bats):
- plan lists pending;
- validate leaves no change;
- apply records history and a run row;
- an edited applied file fails;
- repair records the change;
- two parallel runs: one waits, then hits the lock timeout;
- destructive without the marker is blocked when the gate is on;
- `CREATE INDEX CONCURRENTLY` in a `.sql.conf` non-transactional file applies;
- a file with `COMMIT` is refused;
- a tampered bundle is rejected;
- drift is detected after a manual `ALTER`;
- `R__` re-runs after a change.

## 4. Companion updates

### `modules/deployer`

- New input `schema_migrations_enabled` (bool, default false), and a new file `schema-migrations.tf`
  with a `schema_migrations` policy document.
- Statements cover create, update, delete and describe on:
  - ECS cluster and task definition (`ecs:CreateCluster`, `DeleteCluster`, `RegisterTaskDefinition`,
    `DeregisterTaskDefinition`, `Describe*`, `TagResource`);
  - S3 bucket configuration on `<name_prefix>-*-migrate-*`;
  - IAM roles and policies `<name_prefix>-*-migrate-*`, with `iam:PassRole` limited to `ecs-tasks`,
    `scheduler` and `ecr`;
  - EC2 SG and rules (tag-scoped, VPC-conditioned like the existing network policy);
  - ECR pull-through rule and creation template;
  - SSM parameter `/<name_prefix>/schema-migrations/*`;
  - CloudWatch log group `/aws/rds/cluster/*/schema-migrations/*`, metric filter and alarm;
  - Scheduler schedule.
- These are scoped by name prefix, as in `cdc.tf`.
- The deployer README and tests are updated, and `check_policy_coverage` (deppolicy) runs against
  `examples/schema-migrations`.

### `modules/cost-estimation`

- New optional inputs:
  - `s3_storage_gb` (default 0);
  - `ecr_storage_gb` (default 0);
  - `scheduler_invocations` (default 0, to report only; free tier).
- Reused inputs: `fargate_vcpu_hours`, `fargate_memory_gb_hours`, `cloudwatch_log_ingestion_gb` and
  `cloudwatch_alarm_count`.
- New pricing data sources, with filters validated in every supported region through the AWS Pricing
  API:
  - S3 `TimedStorage-ByteHrs` Standard;
  - ECR `TimedStorage-ByteHrs`.
- The submodule calls it with assumptions it can override:
  - 30 runs × 10 minutes;
  - 0.3 GB of ECR storage;
  - 0.1 GB of S3 storage;
  - 0.02 GB of logs;
  - 1 alarm when enabled.
- The `cost-estimation` README documents the assumptions.

### Root module

No inputs, outputs or resources change. The README gains a "Schema migrations" section, and
`examples/schema-migrations` is added. `examples/complete` gets the submodule (Principle IX).

### CI (`.github/workflows/terraform-ci.yml` and new `runner-image.yml`)

- `terraform-ci.yml`: add `actionlint`, `zizmor`, `hadolint`, shellcheck on `runner/migrate`, and
  `make test-runner`.
- `runner-image.yml` runs on pushes to the release-please PR branch (`release-please--branches--main`)
  whenever `modules/schema-migrations/runner/**` or the manifest version changes:
  1. read the version from `.release-please-manifest.json`;
  2. build multi-arch with buildx;
  3. Trivy scan (HIGH and CRITICAL fail);
  4. size check (under 300 MB compressed);
  5. attach SBOM and provenance;
  6. push `vX.Y.Z` to ECR Public through OIDC;
  7. sign with cosign keyless;
  8. commit the digest into `modules/schema-migrations/locals.tf` on the release PR branch.

  The merged release tag therefore always pins its own image digest.
- On the release tag itself, the workflow only re-verifies the signature and digest. The module pins by digest and
  never by tag alone, so tag mutability does not matter.
