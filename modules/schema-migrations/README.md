# Schema migrations submodule

GitOps schema migrations for an Aurora PostgreSQL cluster created by the root module. SQL migration files
live in the application's repository. A pull request lists what is pending and runs it in a transaction
that is rolled back; a merge applies it through each environment, behind that environment's GitHub
approval rules. The runner is [Flyway Community](https://github.com/flyway/flyway) in a small image
(`runner/`), run as an on-demand ECS Fargate task inside the cluster's VPC.

The root module is unchanged. Use this submodule next to it, once per cluster (or once per database, with
`instance_name`).

It creates, per instance:

- an ECS task definition (ARM64, 0.5 vCPU / 1 GB, read-only root filesystem) and, unless
  `runner.ecs_cluster_arn` is set, an ECS cluster. Nothing runs between migrations.
- a security group for the task, and an ingress rule on the cluster's security group for port 5432
  (`cluster_ingress`). The task needs HTTPS to AWS APIs (`network.api_egress`).
- an ECR pull-through cache rule for ECR Public (`runner.create_pull_through_cache_rule`), with an immutable,
  KMS-encrypted repository template, so tasks pull `public.ecr.aws/kbrockhoff/pgaurora-migrator` without
  internet access after the first pull.
- an artifact bucket (`bundles/`, `runs/`, `snapshots/`), versioned and encrypted with the cluster's key.
- the execution and task roles. The task connects as `database.migrator_username` with IAM database
  authentication and TLS `verify-full`: no password exists.
- a pipeline role for the [shared workflow](../../.github/workflows/schema-migrations.yml), trusted
  through GitHub OIDC for the subjects you list and for released tags of the shared workflow only
  (`job_workflow_ref`). With `pipeline_identity.create_role = false`, attach `pipeline_policy_json` to
  your own role instead.
- the run configuration parameter (`/<name_prefix>/schema-migrations/<instance>`), which the workflow reads.
- a log group, metric filters for failed, lock_timeout, bundle_rejected, destructive_blocked and abandoned
  runs, and (Production and MissionCritical, or `alarms.enabled`) an alarm on them.
- with `drift_check.schedule`, an EventBridge Scheduler schedule that runs `drift` mode.

Estimated cost: under USD 1 a month for a Development instance at 30 runs of 10 minutes
(`monthly_cost_estimate`).

## Usage

Declare the migration role on the cluster: an IAM `read_write` app user whose `schemas` include the
history schema and the schemas it manages. The setup creates those schemas and grants the role
`USAGE, CREATE`; objects it creates are covered by the default privileges for every other app user.

```hcl
module "main" {
  source = "kbrockhoff/pgaurora/aws"
  # ...
  users_config = {
    app_users = {
      schema_migrator = { access = "read_write", schemas = ["schema_migrations", "app"] }
      app_rw          = { access = "read_write", schemas = ["app"] }
    }
  }
}

module "migrations" {
  source = "kbrockhoff/pgaurora/aws//modules/schema-migrations"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Production"
  instance_name    = "app"

  database = {
    cluster_id           = module.main.cluster_id
    writer_endpoint      = module.main.writer_endpoint
    port                 = module.main.port
    database_name        = module.main.database_name
    security_group_id    = module.main.security_group_id
    migrator_connect_arn = module.main.app_user_connect_arns["schema_migrator"]
  }
  # network defaults to the VPC tagged NetworkTags = standard and its subnets tagged nonroutable
  kms_key_arn     = module.main.kms_key_arn
  managed_schemas = ["app"]

  # This environment's subjects only
  pipeline_identity = {
    oidc_provider_arn = var.oidc_provider_arn
    subjects          = ["repo:example-org/example-app:environment:production"]
  }
  alarms = {
    sns_topic_arn = module.main.alarm_topic_arn
  }
}
```

Then, in the application repository:

1. In each GitHub environment, set the variables `MIGRATIONS_ROLE_ARN` (`pipeline_role_arn`),
   `MIGRATIONS_CONFIG_PARAMETER` (`config_parameter_name`) and `AWS_REGION`.
2. Copy [`examples/schema-migrations/caller-workflow.yml`](../../examples/schema-migrations/caller-workflow.yml)
   to `.github/workflows/` and pin `uses:` to the same release tag as the module `source`.
3. Give the production environment required reviewers, with "prevent self-review" on.

See [`examples/schema-migrations`](../../examples/schema-migrations) for a complete configuration.

## Migration files

| File | Meaning |
|---|---|
| `V<version>__<description>.sql` | Versioned. Runs once, in version order, in its own transaction. Never edit it after it is applied. |
| `R__<description>.sql` | Repeatable. Runs after the versioned files whenever its checksum changes (views, functions). |
| `V<version>__<description>.sql.conf` with `executeInTransaction=false` | The file runs outside a transaction. Required for `CREATE INDEX CONCURRENTLY`; put one statement in such a file. |

- Unqualified names resolve in `managed_schemas` (`search_path`). The history tables
  (`flyway_schema_history`, `migration_runs`) are in `history_schema`.
- Placeholder replacement is off, so `${…}` in PL/pgSQL bodies is left alone.
- Transaction control (`BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`, …) and psql meta-commands are refused:
  they would break the validate transaction and Flyway's own transaction handling.
- `lock_timeout` (30s in Development, 5s in UAT and above) and `statement_timeout` (15min) apply to every
  statement. A blocked `ALTER TABLE` fails fast instead of queueing every query on the table behind it.

### Modes

| Mode | What it does | Changes the database |
|---|---|---|
| `plan` | Lists pending files, flags destructive statements and checks that applied files are unchanged | No (writes a run row) |
| `validate` | Runs the pending files in one transaction and rolls it back. Files with `executeInTransaction=false` are listed as not validated. Off in Production and MissionCritical (`execution.allow_validate`). | No |
| `apply` | Applies the pending files, then saves a `pg_dump --schema-only` snapshot to `snapshots/runs/<run>/schema.sql` and `snapshots/latest.sql` | Yes |
| `repair` | Realigns checksums of applied files (deliberate comment or whitespace edits) and removes failed rows. The run is recorded with mode `repair`. | History only |
| `drift` | Compares the live schema with `snapshots/latest.sql`. Exit 6 and a diff in the summary when they differ. | No |

The workflow's `mode` input combines them: `plan-validate` for pull requests, `plan-apply` after a merge.

### Exit codes and results

Each run writes `runs/<run>/result.json` and `summary.md` and logs one `MIGRATION_RESULT status=<s>` line.

| Exit | Status | Meaning |
|---|---|---|
| 0 | `ok` | Done |
| 2 | `failed` | A migration or validation failed; `error` names the file, line and SQLSTATE |
| 3 | `lock_timeout` | Another run held the migration lock for `queue_timeout` |
| 4 | `bundle_rejected` | Checksum mismatch, unexpected file names or paths in the bundle |
| 5 | `destructive_blocked` | A destructive statement without a marker, with `execution.destructive_gate` on |
| 6 | `drift` | The schema differs from the last apply |
| 7 | — | Configuration error |

Runs that never reported (task killed) are marked `abandoned` by the next run.

## Destructive statements

`DROP` of a table, schema, view, sequence, type, function, index or similar object, `ALTER TABLE … DROP`
(columns, constraints), `TRUNCATE` and `DELETE` without `WHERE` are reported by `plan` in every
environment. Comments, string literals and dollar-quoted bodies are ignored. With `execution.destructive_gate` (UAT and above), `apply` refuses a file
containing one unless the file has a marker with a reason:

```sql
-- pgaurora:allow-destructive legacy_code unused since release 2.3
ALTER TABLE orders DROP COLUMN legacy_code;
```

The reason is recorded in the run result.

## Runbooks

- **Object ownership.** Only the owner can `ALTER` an object. Make `schema_migrator` the only role that
  creates objects in its schemas. For objects created earlier by another role, run once, as the master
  user: `REASSIGN OWNED BY old_owner TO schema_migrator;` or, per object,
  `ALTER TABLE app.orders OWNER TO schema_migrator;`.
- **Existing database.** Set `execution.baseline_version` to the version that describes the current schema.
  The first run records that baseline and applies only later versions.
- **Edited applied file.** `plan` and `apply` fail with `VALIDATE_ERROR`. Revert the edit and add a new
  version. If the edit was deliberate (comments, whitespace), run the workflow with `mode: repair`.
- **Manual runs** (`repair`, `drift`, a one-off `plan`, the lock test): the example caller
  (`examples/schema-migrations/caller-workflow.yml`) has a `workflow_dispatch` trigger with `environment`
  and `mode` inputs. A manual run goes through the same environment and its required reviewers.
- **Rollback.** Migrations are forward-only: fix forward with a new version. For data loss, restore the
  cluster to a point in time just before the run (its `started_at` is in `migration_runs` and the job
  summary) as a new cluster with `aws rds restore-db-cluster-to-point-in-time`, compare, and copy back what
  was lost. To replace the cluster instead, snapshot the restored cluster and create it through the root
  module's `cluster_config.snapshot_identifier`. **Before any run reaches a restored cluster**, stop the bad
  migration from running again: the restored history predates it, so the next `apply` would see it as
  pending. In a reviewed pull request, replace the bad file's statements with a no-op (`SELECT 1;`) under
  the same version, or move it out of the migrations directory and raise later versions past it. Then
  point this submodule's `database` input at the restored cluster, `terraform apply`, and run `plan` to
  confirm the pending list before any `apply`.
- **Failed concurrent index.** A failed `CREATE INDEX CONCURRENTLY` leaves an `INVALID` index and a failed
  history row (`non_transactional: true` in the result). Flyway refuses every later run until the failed
  row is gone, so a new migration cannot clean it up. Drop the index by hand as the migrator
  (`DROP INDEX CONCURRENTLY IF EXISTS app.<name>;`), run the workflow with `mode: repair` (it removes the
  failed row, through the environment's approval gate), fix the file if needed, and run `apply` again.
- **Expand and contract.** Add the new column nullable, backfill in batches, switch the application, and
  drop the old column in a later release behind the destructive marker.
- **Lock timeouts.** `lock_timeout` failures mean a long transaction held the table. Retry at a quieter
  time; do not raise `lock_timeout` in production without reason.

## Network

The task runs in the VPC tagged `<networktags_name> = "standard"` (default key `NetworkTags`), in its
subnets tagged `nonroutable`, with the security group above. `network.vpc_id` and `network.subnet_ids`
override them; explicit subnets without a VPC set the VPC to theirs. The subnets need:

- port 5432 to the cluster (the ingress rule is created unless `cluster_ingress = false`);
- HTTPS to S3, ECR (API and Docker registry) and CloudWatch Logs, through VPC endpoints or NAT. The IAM
  authentication token is signed locally and needs no endpoint. `network.api_egress` narrows the egress to prefix lists and CIDRs; without it, 443 is open to
  `0.0.0.0/0`.
- **The first pull of a new image tag may need a route to the internet** even with ECR VPC endpoints,
  because the pull-through cache fetches it from ECR Public. Provide NAT for that pull, or pull each new
  tag once from a subnet that has it.

## Notes

- **Log group name.** Run logs go to `/aws/rds/cluster/<cluster_id>/schema-migrations/<instance>`, which
  the root module's key policy already covers. IAM policies and console filters on
  `/aws/rds/cluster/<cluster_id>/*` also match this group.
- **PostgreSQL major version.** `pg_dump` must be at least the server's major version. The image ships the
  PostgreSQL 17 client, which covers 15, 16 and 17. A new image is published before the root module
  accepts 18.
- **Image.** `runner.image_uri` overrides the default, which is the release's image pinned by digest.
  [`runner/README.md`](runner/README.md) describes the image contract and how it is built and tested.

## Environment defaults

| Setting | Ephemeral, Development, Testing, None | UAT | Production, MissionCritical |
|---|---|---|---|
| `lock_timeout` | 30s | 5s | 5s |
| `statement_timeout` / `queue_timeout` / `run_timeout` | 15min / 10min / 60min | ← | ← |
| `allow_validate` | true | true | false |
| `destructive_gate` | false | true | true |
| Log retention (days) | 7 | 90 (365 with `retention.extended`) | 90 (365 with `retention.extended`) |
| Bundle and run retention (days) | 90 | 400 | 400 |
| Bucket `force_destroy` | true | false | false |
| Failure alarm | `alarms.enabled` | `alarms.enabled` | on |

Every value can be overridden through `execution`, `retention`, `alarms` and `artifact_bucket`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_cost_estimation"></a> [cost\_estimation](#module\_cost\_estimation) | ../cost-estimation | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_metric_filter.failed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_metric_filter) | resource |
| [aws_cloudwatch_metric_alarm.failed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_ecr_pull_through_cache_rule.ecr_public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecr_pull_through_cache_rule) | resource |
| [aws_ecr_repository_creation_template.ecr_public](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecr_repository_creation_template) | resource |
| [aws_ecs_cluster.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_cluster) | resource |
| [aws_ecs_task_definition.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_task_definition) | resource |
| [aws_iam_role.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.repository_creation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.scheduler](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.repository_creation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.scheduler](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_s3_bucket.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_ownership_controls.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.artifacts](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [aws_scheduler_schedule.drift](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/scheduler_schedule) | resource |
| [aws_security_group.runner](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_ssm_parameter.config](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [aws_vpc_security_group_egress_rule.to_aws_apis_any](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.to_aws_apis_cidr](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.to_aws_apis_prefix_list](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.to_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.cluster_from_runner](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_database"></a> [database](#input\_database) | The database this instance migrates, from the cluster module's outputs.<br/>- cluster\_id: cluster\_id output (names the log group).<br/>- writer\_endpoint, port, database\_name: where the runner connects.<br/>- security\_group\_id: the cluster's security group (security\_group\_id output).<br/>- migrator\_username: the IAM-authenticated read-write app user declared in the cluster's<br/>  users\_config that owns the migrated objects.<br/>- migrator\_connect\_arn: app\_user\_connect\_arns[migrator\_username] from the cluster module. | <pre>object({<br/>    cluster_id           = string<br/>    writer_endpoint      = string<br/>    port                 = optional(number, 5432)<br/>    database_name        = string<br/>    security_group_id    = string<br/>    migrator_username    = optional(string, "schema_migrator")<br/>    migrator_connect_arn = string<br/>  })</pre> | n/a | yes |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of the cluster's customer managed KMS key (kms\_key\_arn output), used for the bucket, logs and cached images | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names, usually the cluster's name\_prefix | `string` | n/a | yes |
| <a name="input_pipeline_identity"></a> [pipeline\_identity](#input\_pipeline\_identity) | The GitHub Actions identity that uploads bundles and starts runs.<br/>- create\_role: create the IAM role. When false, attach pipeline\_policy\_json to an existing role.<br/>- oidc\_provider\_arn: the account's token.actions.githubusercontent.com OIDC provider.<br/>- subjects: allowed OIDC sub claims for this environment only, such as<br/>  repo:<org>/<repo>:environment:production or repo:<org>/<repo>:pull\_request.<br/>- workflow\_refs: allowed job\_workflow\_ref claims. The default allows only released tags of this<br/>  module's shared workflow. An empty list drops the condition (not recommended).<br/>- repository\_ids: optional immutable repository IDs (repository\_id claim).<br/>- max\_session\_duration: role session limit, at least run\_timeout + 10 minutes (the workflow polls the<br/>  task for the whole run). | <pre>object({<br/>    create_role          = optional(bool, true)<br/>    oidc_provider_arn    = optional(string)<br/>    subjects             = optional(list(string), [])<br/>    workflow_refs        = optional(list(string), ["kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@refs/tags/v*"])<br/>    repository_ids       = optional(list(string), [])<br/>    max_session_duration = optional(number, 7200)<br/>  })</pre> | n/a | yes |
| <a name="input_alarms"></a> [alarms](#input\_alarms) | Failure alarm. enabled = null takes the environment default (on for Production and MissionCritical). sns\_topic\_arn is the cluster's alarm\_topic\_arn output. | <pre>object({<br/>    enabled       = optional(bool)<br/>    sns_topic_arn = optional(string, "")<br/>  })</pre> | `{}` | no |
| <a name="input_artifact_bucket"></a> [artifact\_bucket](#input\_artifact\_bucket) | Artifact bucket settings. name = null uses <name\_prefix>-<instance\_name>-migrate-<account>-<region>. force\_destroy = null takes the environment default (true in Baseline types). | <pre>object({<br/>    name          = optional(string)<br/>    force_destroy = optional(bool)<br/>  })</pre> | `{}` | no |
| <a name="input_cluster_ingress"></a> [cluster\_ingress](#input\_cluster\_ingress) | Add the PostgreSQL ingress rule from the runner security group to database.security\_group\_id | `bool` | `true` | no |
| <a name="input_cost_assumptions"></a> [cost\_assumptions](#input\_cost\_assumptions) | Cost estimate settings: enabled (calls the Pricing API through the aws.pricing provider), runs per month and minutes per run | <pre>object({<br/>    enabled         = optional(bool, true)<br/>    runs_per_month  = optional(number, 30)<br/>    minutes_per_run = optional(number, 10)<br/>  })</pre> | `{}` | no |
| <a name="input_data_tags"></a> [data\_tags](#input\_data\_tags) | Additional tags for resources that hold migration bundles, results and schema snapshots | `map(string)` | `{}` | no |
| <a name="input_drift_check"></a> [drift\_check](#input\_drift\_check) | Optional scheduled drift check: an EventBridge Scheduler rate() or cron() expression, or null for none | <pre>object({<br/>    schedule = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_environment_type"></a> [environment\_type](#input\_environment\_type) | Environment type for configuration defaults: None, Ephemeral, Development, Testing, UAT, Production, MissionCritical | `string` | `"Development"` | no |
| <a name="input_execution"></a> [execution](#input\_execution) | Run behavior. Null values take the environment defaults.<br/>- lock\_timeout, statement\_timeout: PostgreSQL session limits for every migration (e.g. "5s", "15min").<br/>- queue\_timeout: how long a run waits for another run on the same database.<br/>- run\_timeout: limit for a whole run.<br/>- allow\_validate: allow the validate mode (off by default for Production and MissionCritical).<br/>- destructive\_gate: refuse destructive statements without an allow marker (on for UAT and above).<br/>- out\_of\_order: allow applying versions lower than the latest applied one.<br/>- baseline\_version: adopt an existing database at this version on the first run. | <pre>object({<br/>    lock_timeout      = optional(string)<br/>    statement_timeout = optional(string)<br/>    queue_timeout     = optional(string)<br/>    run_timeout       = optional(string)<br/>    allow_validate    = optional(bool)<br/>    destructive_gate  = optional(bool)<br/>    out_of_order      = optional(bool, false)<br/>    baseline_version  = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_history_schema"></a> [history\_schema](#input\_history\_schema) | Schema that holds flyway\_schema\_history and migration\_runs. It must be one of the migrator user's schemas in the cluster's users\_config. | `string` | `"schema_migrations"` | no |
| <a name="input_instance_name"></a> [instance\_name](#input\_instance\_name) | Name of this migration instance, unique per cluster. Resources are named <name\_prefix>-<instance\_name>-migrate. | `string` | `"default"` | no |
| <a name="input_managed_schemas"></a> [managed\_schemas](#input\_managed\_schemas) | Schemas the migrations manage. They are dumped for schema snapshots and drift checks. | `list(string)` | <pre>[<br/>  "public"<br/>]</pre> | no |
| <a name="input_network"></a> [network](#input\_network) | Where the runner task runs. By default the VPC tagged <networktags\_name> = "standard" and its subnets<br/>tagged "nonroutable"; vpc\_id and subnet\_ids override them (explicit subnets also set the VPC).<br/>The module creates no VPC endpoints or NAT. The subnets must reach S3, ECR, CloudWatch Logs and STS on<br/>443. api\_egress narrows that HTTPS egress: prefix\_list\_ids (for example the S3 gateway endpoint's<br/>managed prefix list) and cidr\_blocks (for example the interface endpoint subnets). When both are<br/>empty, HTTPS egress is allowed to any destination. | <pre>object({<br/>    vpc_id     = optional(string, "")<br/>    subnet_ids = optional(list(string), [])<br/>    api_egress = optional(object({<br/>      prefix_list_ids = optional(list(string), [])<br/>      cidr_blocks     = optional(list(string), [])<br/>    }), {})<br/>  })</pre> | `{}` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable' | `string` | `"NetworkTags"` | no |
| <a name="input_retention"></a> [retention](#input\_retention) | Retention. Null values take the environment defaults.<br/>- log\_days: run log retention.<br/>- bundle\_days: retention of bundles and run results.<br/>- extended: use 365-day log retention in Enhanced environment types. Set it when the cluster's<br/>  compliance\_config asks for extended log retention. | <pre>object({<br/>    log_days    = optional(number)<br/>    bundle_days = optional(number)<br/>    extended    = optional(bool, false)<br/>  })</pre> | `{}` | no |
| <a name="input_runner"></a> [runner](#input\_runner) | Runner task settings.<br/>- image\_uri: a full image URI pinned by digest (for a mirror). Null runs the module's pinned image<br/>  through the pull-through cache.<br/>- cpu, memory: Fargate task size.<br/>- cpu\_architecture: ARM64 or X86\_64.<br/>- ecs\_cluster\_arn: an existing ECS cluster. Null creates one.<br/>- create\_pull\_through\_cache\_rule: create the ECR pull-through cache rule for public.ecr.aws under<br/>  repository\_prefix (default <name\_prefix>-mig-<instance\_name>, cut to 30 characters). Set false to<br/>  reuse an existing public.ecr.aws rule, and give its prefix. | <pre>object({<br/>    image_uri                      = optional(string)<br/>    cpu                            = optional(number, 512)<br/>    memory                         = optional(number, 1024)<br/>    cpu_architecture               = optional(string, "ARM64")<br/>    ecs_cluster_arn                = optional(string)<br/>    create_pull_through_cache_rule = optional(bool, true)<br/>    repository_prefix              = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_artifact_bucket_name"></a> [artifact\_bucket\_name](#output\_artifact\_bucket\_name) | Name of the bucket for bundles, run results and schema snapshots |
| <a name="output_config_parameter_name"></a> [config\_parameter\_name](#output\_config\_parameter\_name) | Name of the SSM parameter holding the run configuration (the shared workflow's config-parameter input) |
| <a name="output_cost_breakdown"></a> [cost\_breakdown](#output\_cost\_breakdown) | Estimated monthly cost by service |
| <a name="output_ecs_cluster_arn"></a> [ecs\_cluster\_arn](#output\_ecs\_cluster\_arn) | ARN of the ECS cluster the runner tasks run in |
| <a name="output_image_uri"></a> [image\_uri](#output\_image\_uri) | The runner image the task runs, pinned by digest |
| <a name="output_log_group_name"></a> [log\_group\_name](#output\_log\_group\_name) | Name of the run log group (/aws/rds/cluster/<cluster id>/schema-migrations/<instance>) |
| <a name="output_monthly_cost_estimate"></a> [monthly\_cost\_estimate](#output\_monthly\_cost\_estimate) | Estimated monthly cost in USD of this instance, from cost\_assumptions |
| <a name="output_pipeline_policy_json"></a> [pipeline\_policy\_json](#output\_pipeline\_policy\_json) | The pipeline permissions as a JSON policy document, for attaching to an existing role |
| <a name="output_pipeline_role_arn"></a> [pipeline\_role\_arn](#output\_pipeline\_role\_arn) | ARN of the GitHub Actions pipeline role, for configure-aws-credentials (null when pipeline\_identity.create\_role is false) |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | ID of the runner security group |
| <a name="output_task_definition_arn"></a> [task\_definition\_arn](#output\_task\_definition\_arn) | ARN of the current runner task definition revision |
| <a name="output_task_definition_family"></a> [task\_definition\_family](#output\_task\_definition\_family) | Family of the runner task definition |
<!-- END_TF_DOCS -->
