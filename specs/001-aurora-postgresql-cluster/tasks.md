---

description: "Task list for the Aurora PostgreSQL Cluster Module (MVP)"
---

# Tasks: Aurora PostgreSQL Cluster Module (MVP)

**Input**: Design documents from `/specs/001-aurora-postgresql-cluster/`
**Prerequisites**: plan.md and spec.md. No enrichment documents (`research.md`, `modules.md`) exist yet, so
the open items in plan.md are handled by the verification tasks T002–T005.

**Organization**: tasks are grouped by tier, following the dependency order Setup → Network & Security
Foundation → Compute & Data → Application → Companion Submodules → Examples & Tests → Polish.

## Format: `[ID] [P?] Description`

- **[ID]**: sequential task number, in execution order
- **[P]**: can run in parallel with the other [P] tasks in the same phase (different files, no data
  dependency)
- Every description names the exact file or files it changes

## Path Conventions

- This is a dedicated module repository, so the root module sits at the repository root (plan.md, Project
  Structure). There is no `iac/` directory.
- Submodules: `modules/password-rotator/`, `modules/proxy/`, `modules/deployer/`, `modules/cost-estimation/`
- Examples: `examples/{defaults,complete,proxy,password-rotator}/`
- Tests: `test/` (Terratest, plan-only) and `tests/` (`terraform test` with mock providers)
- Spec references: FR-### is from spec.md. "Plan §X" is a section of plan.md.

---

## Phase 1: Setup

**Purpose**: version constraints, the input contract, the defaults tables, data sources, and the
verifications that the plan left open

- [X] T001 Update `versions.tf`:
  - set `required_version = ">= 1.11"` and `hashicorp/aws` to `">= 6.0, < 7.0"`, keeping
    `configuration_aliases = [aws.pricing]`
  - set `module_version` in the `locals` block to `"v0.1.0"`
- [X] T002 [P] Pin the rotation application version. Run
  `aws serverlessrepo list-application-versions --application-id arn:aws:serverlessrepo:us-east-1:297356227824:applications/SecretsManagerRDSPostgreSQLRotationMultiUser --region us-east-1`
  and record the newest `SemanticVersion`, the template parameter names (`endpoint`, `functionName`,
  `vpcSubnetIds`, `vpcSecurityGroupIds`, `kmsKeyArn`, `masterSecretArn`, `masterSecretKmsKeyArn`) and the
  required capabilities in the "Implementation notes" section of
  `specs/001-aurora-postgresql-cluster/plan.md`
- [X] T003 [P] Confirm the lowest `hashicorp/aws` 6.x release that supports all of the following, raise the
  floor in `versions.tf` if needed, and record the result in the "Implementation notes" section of
  `specs/001-aurora-postgresql-cluster/plan.md`:
  - `aws_db_proxy.default_auth_scheme`
  - `serverlessv2_scaling_configuration.seconds_until_auto_pause`
  - `aws_secretsmanager_secret_version.secret_string_wo`
  - the ephemeral `aws_secretsmanager_random_password`
  - `aws_rds_cluster.manage_master_user_password` together with `snapshot_identifier`
- [X] T004 [P] Confirm from the RDS Proxy API and provider documentation that `default_auth_scheme = "IAM_AUTH"`
  gives end-to-end IAM authentication for Aurora PostgreSQL with no `auth` blocks and no secrets, and which
  permissions the proxy role needs (`rds-db:connect` on the dbuser ARNs). Record the outcome in the
  "Implementation notes" section of `specs/001-aurora-postgresql-cluster/plan.md`. If end-to-end IAM is not
  supported, stop and raise it for a spec decision. Do not add secrets for IAM users (FR-019, FR-026).
- [X] T005 [P] Align the scalability bullet in `specs/001-aurora-postgresql-cluster/spec.md` with FR-003 and
  plan §Compute Resources: the Baseline types scale to zero (minimum capacity 0) for every size category, and
  the source-derived minimums (0.5, 2, 4, 8) apply when the Enhanced types use the serverless override
- [X] T006 Rewrite `variables.tf` with the typed contract from plan §Security and §Environment Configuration.
  Keep `enabled`, `name_prefix`, `tags`, `data_tags`, `environment_type` and `networktags_name`, and the
  existing `encryption_config`, `alarms_config`, `monitoring_config` and `cost_estimation_config`. Add:
  - **`cluster_config`**: `engine_version` (default `"17"`), `size_category`
    (`8G|32G|128G|256G`, default `8G`), `compute_model` (`serverless|provisioned|null`), `instance_class`,
    `min_capacity`, `max_capacity`, `reader_count` (0–15 or null), `io_optimized`, `database_name`,
    `snapshot_identifier`, `deletion_protection` (final snapshots: top-level `keep_final_snapshot`),
    `apply_immediately`, `preferred_backup_window`, `preferred_maintenance_window`,
    `allow_major_version_upgrade`, `master_password_rotation_days`,
    `cluster_parameters`/`instance_parameters` (list of `{name, value, apply_method}`)
  - **`network_config`**: `subnet_ids`, `allowed_security_group_ids`, `allowed_cidr_blocks`
  - **`users_config`**: `app_users` as a map of `{access, auth, schemas}`, `human_users` as a map of
    `{access, schemas}`, `password_rotation_days` (default 30), `secretsmanager_egress_cidr_blocks`
  - **`extensions`**: list of `{name, schema, version}`
  - **`setup_config`**: `data_api_enabled`, `additional_sql_statements`
  - **`compliance_config`**: `audit_logging_enabled`, `log_retention_days`, `backup_retention_days`. This is
    the only override for backup retention; `cluster_config` deliberately has no retention field.

  Every object needs a description and `validation` blocks covering:
  - engine major in 15, 16 or 17
  - the size category list
  - user names matching `^[a-z_][a-z0-9_]{0,62}$`
  - `access` in `read_write|read_only` and `auth` in `iam|password`
  - `reader_count` between 0 and 15
  - CIDR syntax
  - extension names against the allowlist (alias `pgvector` → `vector`)
- [X] T007 Extend `locals.tf` with `environment_defaults` for all seven types (the table in plan
  §Environment Configuration): compute model, min ACU and auto-pause, readers, backup retention, deletion
  protection and final snapshot, `apply_immediately`, log retention, monitoring interval, Performance Insights,
  alarms, KMS deletion window and secret recovery window. Also add:
  - the size category maps: serverless ACU ranges for Baseline and Enhanced, and provisioned classes for UAT
    and for Production/MissionCritical, as in plan §Compute Resources
  - `effective_*` locals that take a non-null override from `cluster_config`, `monitoring_config`,
    `alarms_config` or `compliance_config` first, and the environment default otherwise
  - the extension allowlist map (name → supported majors, preload library, extra parameters), including
    `vector`, `postgis`, `postgis_topology`, `postgis_raster`, `fuzzystrmatch`, `pg_stat_statements`,
    `pg_trgm`, `pgcrypto`, `uuid-ossp`, `citext`, `hstore`, `btree_gin`, `btree_gist`, `tablefunc`, `pgaudit`
    and `pg_cron`
  - the merged `shared_preload_libraries` value, which always includes `pg_stat_statements` and adds
    `pgaudit` when audit logging is enabled
  - a `setup_requested` flag that is true when any users, extensions or additional statements are declared
- [X] T008 Extend `dependencies.tf` with:
  - `data "aws_subnets" "database"`, filtering on tag `var.networktags_name = "database"` and skipped when
    `network_config.subnet_ids` is set
  - `data "aws_subnet"` for each selected subnet, plus locals for `vpc_id` and the sorted AZ list
  - `data "aws_rds_engine_version"` to resolve the default minor when only a major is given
  - `data "aws_rds_orderable_db_instance"` with `preferred_instance_classes` for the `r8g` → `r7g` fallback
    (provisioned only)
  - `data "aws_db_cluster_snapshot"`, used only when `snapshot_identifier` is set
  - a `local.parameter_group_family = "aurora-postgresql<major>"`
- [X] T009 [P] Turn on the commented-out TFLint steps (setup, init, run) in `.github/workflows/terraform-ci.yml`,
  and add `modules/password-rotator`, `modules/proxy` and `tests/` (`terraform test`) to the validation steps
- [X] T010 [P] Create the empty structure from plan §Project Structure: `templates/`, `modules/password-rotator/`,
  `modules/proxy/`, `examples/proxy/`, `examples/password-rotator/` and `tests/`. Each module and example
  directory gets a `versions.tf` that matches T001

**Checkpoint**: run `terraform init -backend=false && terraform validate` at the root. It must pass with the
new variables, locals and data sources.

---

## Phase 2: Network & Security Foundation

**Purpose**: the subnet group, security group, KMS key policy, log groups and monitoring role. Every
compute and data resource depends on these.

**⚠️ CRITICAL**: no Phase 3 work starts until this phase's checkpoint passes.

- [X] T011 [P] Create `network.tf`:
  - `aws_db_subnet_group.main` from the selected subnets
  - `aws_security_group.cluster` with no inline rules
  - `aws_vpc_security_group_ingress_rule` on TCP 5432, one for each `allowed_security_group_ids` entry and one
    for each `allowed_cidr_blocks` entry (keyed by value)
  - a `precondition` requiring at least 2 distinct AZs, or 3 when the effective reader count is 2 or more
    (FR-014, FR-015)
- [X] T012 [P] Extend the key policy in `kms.tf` (FR-012, plan §Security). Keep root administration and SNS,
  and add:
  - RDS grants (`kms:CreateGrant`, `kms:ListGrants`, `kms:RevokeGrant` with
    `kms:GrantIsForAWSResource = true`)
  - Secrets Manager use through `kms:ViaService = secretsmanager.<region>.<dns_suffix>`
  - CloudWatch Logs, scoped by `kms:EncryptionContext:aws:logs:arn` to
    `arn:<partition>:logs:<region>:<account>:log-group:/aws/rds/*/${name_prefix}*` and to the rotator and
    proxy log groups
  - `cloudwatch.amazonaws.com` `kms:Decrypt`/`GenerateDataKey*`, so alarms can publish to the encrypted SNS
    topic
  - `events.rds.amazonaws.com` `kms:Decrypt`/`GenerateDataKey*`, so RDS event notifications can publish to
    the encrypted SNS topic (FR-022)

  Set the deletion window from `local.effective_kms_deletion_window_days`.
- [X] T013 [P] Create `cloudwatch.tf` with `aws_cloudwatch_log_group.postgresql`
  (`/aws/rds/cluster/${name_prefix}/postgresql`), encrypted with the module key, with retention from
  `local.effective_log_retention_days` and `common_data_tags` (FR-021). Add an `upgrade` log group when the
  engine needs one, so it exists before the export
- [X] T014 [P] Create `monitoring.tf` with the Enhanced Monitoring IAM role, trusted by
  `monitoring.rds.amazonaws.com`, with the `AmazonRDSEnhancedMonitoringRole` managed policy attached. Create
  it only when the effective monitoring interval is greater than 0

**Checkpoint**: run `terraform validate` at the root, then `terraform plan` on `examples/defaults` (the
existing example), which must succeed with the subnet group, security group, key and log group planned.

---

## Phase 3: Compute & Data Tier

**Purpose**: the Aurora cluster, instances, parameter groups, snapshot restore, users, credentials, the
rotator submodule, and Data API setup with extensions

### Parameter groups and cluster

- [X] T015 Create `parameter-groups.tf` (FR-004, FR-016a, FR-024):
  - `aws_rds_cluster_parameter_group.main`, with the family from `local.parameter_group_family`. It always
    sets `rds.force_ssl = 1`, `shared_preload_libraries` from T007 (`apply_method = "pending-reboot"`), the
    pgAudit parameters when audit logging is enabled (`pgaudit.log = 'ddl,role'`,
    `pgaudit.role = 'rds_pgaudit'`), and `cron.database_name` when `pg_cron` is listed. Consumer
    `cluster_parameters` are merged on top, but `rds.force_ssl` can never be overridden.
  - `aws_db_parameter_group.main`, holding consumer `instance_parameters` only.
  - `create_before_destroy` on both.
- [X] T016 Create `aws_rds_cluster.main` in `main.tf` (FR-001, FR-003, FR-003a, FR-005, FR-007, FR-009–FR-013,
  FR-017):
  - Engine: `engine = "aurora-postgresql"`, `engine_mode = "provisioned"`, `engine_version` from T008.
  - Network: the subnet group and security group from T011.
  - Encryption: `storage_encrypted = true` with the module key.
  - Storage: `storage_type = local.effective_io_optimized ? "aurora-iopt1" : ""`.
  - Credentials: `manage_master_user_password = true`, `master_user_secret_kms_key_id` = module key,
    `master_username = "postgres"`, `iam_database_authentication_enabled = true`.
  - Data API: `enable_http_endpoint = local.setup_requested || setup_config.data_api_enabled`.
  - `database_name` is null when restoring a snapshot.
  - `snapshot_identifier`.
  - `serverlessv2_scaling_configuration`, only for the serverless model, with `min_capacity`,
    `max_capacity` and `seconds_until_auto_pause`.
  - Backups and lifecycle: backup retention, the backup and maintenance windows, `deletion_protection`,
    `skip_final_snapshot`, `final_snapshot_identifier`, `copy_tags_to_snapshot = true`,
    `apply_immediately`, `allow_major_version_upgrade`.
  - `enabled_cloudwatch_logs_exports = ["postgresql"]`.
  - `common_data_tags`.
  - `lifecycle.ignore_changes = [snapshot_identifier, final_snapshot_identifier]`.
  - `depends_on` the log group from T013.
- [X] T017 Add the snapshot preconditions to `aws_rds_cluster.main` in `main.tf` (FR-007, plan §Data Storage).
  When `snapshot_identifier` is set, the snapshot's engine must be `aurora-postgresql` and its major version
  15–17. The error message must point to the README section "Restoring snapshots from older major versions".
- [X] T018 Add `aws_rds_cluster_instance.main` to `main.tf`, keyed `"01".."NN"` for 1 + the effective reader
  count (FR-002, FR-008, FR-023):
  - `instance_class` is `db.serverless` or the provisioned class (with the T008 fallback)
  - the instance parameter group
  - `availability_zone` assigned round-robin from the sorted AZs
  - `promotion_tier` 0 for `"01"` and 1 for the others
  - `monitoring_interval` and `monitoring_role_arn` from T014
  - `performance_insights_enabled`, `performance_insights_kms_key_id` and
    `performance_insights_retention_period = 7` when enabled
  - `auto_minor_version_upgrade = true`
  - `apply_immediately`
  - `common_data_tags`

### Users and credentials

- [X] T019 Create `users.tf` with the IAM user locals (FR-019, FR-020):
  - a map of every IAM-auth app user and every human user to its connect ARN,
    `arn:<partition>:rds-db:<region>:<account>:dbuser:<cluster_resource_id>/<name>`
  - each human user's effective access, defaulting to `read_only`
  - each user's effective schema list, defaulting to `["public"]`
- [X] T020 Add the password-user secrets to `users.tf` (FR-019a):
  - `aws_secretsmanager_secret.password_user` for each `auth = "password"` app user, named
    `${name_prefix}/users/<name>`, with the module key, the recovery window from the environment defaults, and
    `common_data_tags`
  - an `ephemeral "aws_secretsmanager_random_password"` for each user (32 characters, excluding `:/@"'\`)
  - `aws_secretsmanager_secret_version.password_user_seed`, using `secret_string_wo` (JSON with `engine`,
    `host`, `port`, `dbname`, `username`, `password`, `masterarn` = the cluster's
    `master_user_secret[0].secret_arn`) and `secret_string_wo_version = 1`
- [X] T021 Create `modules/password-rotator/variables.tf`, `locals.tf`, `main.tf` and `outputs.tf` (FR-019c):
  - **Inputs**: `enabled`, `name_prefix`, `subnet_ids`, `vpc_id`, `vpc_cidr_block`,
    `cluster_security_group_id` (required), `master_secret_arn`,
    `kms_key_arn`, `secretsmanager_egress_cidr_blocks` (default: the VPC CIDR), `log_retention_days`,
    `application_version` (default: the version pinned in T002), `tags`
  - **Application ARN**: a partition → application ARN map. Commercial is set. GovCloud and China fail a
    `precondition` until GovCloud is confirmed.
  - **`aws_security_group.rotator`**: egress TCP 5432 to `cluster_security_group_id` only (an
    `aws_vpc_security_group_egress_rule` with `referenced_security_group_id`, never the VPC CIDR), and egress
    TCP 443 to `secretsmanager_egress_cidr_blocks`. No ingress.
  - **`aws_cloudwatch_log_group.rotator`**: `/aws/lambda/${name_prefix}-pwrotator`, KMS-encrypted.
  - **`aws_serverlessapplicationrepository_cloudformation_stack.rotator`**, with `semantic_version` pinned,
    capabilities `CAPABILITY_IAM` and `CAPABILITY_RESOURCE_POLICY`, and parameters `endpoint`
    (`https://secretsmanager.<region>.<dns_suffix>`), `functionName`, `vpcSubnetIds`, `vpcSecurityGroupIds`,
    `kmsKeyArn`, `masterSecretArn` and `masterSecretKmsKeyArn`.
  - **Outputs**: `rotation_lambda_arn` (from the stack outputs) and `security_group_id`.
- [X] T022 Wire the rotator into `users.tf` (FR-019a, FR-019b):
  - `module "password_rotator"` with `enabled = local.has_password_users`
  - an `aws_vpc_security_group_ingress_rule` on the cluster security group admitting the rotator security
    group on 5432
  - `aws_secretsmanager_secret_rotation.password_user` for each password user, with the rotator ARN,
    `rotate_immediately = true` and `automatically_after_days = users_config.password_rotation_days`. It
    `depends_on` `terraform_data.setup` (T026), so the roles exist before the first rotation.
  - When no password users are declared, nothing is created.
- [X] T023 Configure master-password rotation on `aws_rds_cluster.main` in `main.tf` (FR-013). When
  `cluster_config.master_password_rotation_days` is set, set the managed master secret's rotation schedule
  through the provider argument confirmed in T003, or through an `aws_secretsmanager_secret_rotation`
  override on the RDS-managed secret if the provider has no native argument. Otherwise keep the RDS default.

### Initial SQL setup (Data API) and extensions

- [X] T024 [P] Create `templates/setup.sql.tftpl` (FR-016, FR-016a, FR-019, FR-020, FR-024), rendering
  idempotent statements, one per delimited block, in this order:
  1. `CREATE SCHEMA IF NOT EXISTS` for every schema referenced by a user or an extension.
  2. `CREATE EXTENSION IF NOT EXISTS "<name>" [WITH SCHEMA ...] [VERSION '...']` for each extension, including
     `pgaudit` when audit logging is enabled.
  3. `DO $$ ... IF NOT EXISTS (SELECT FROM pg_roles ...) THEN CREATE ROLE ... LOGIN; END IF; $$` for each
     user, plus `<name>_clone` `IN ROLE <name>` for password users.
  4. `GRANT rds_iam` to IAM users only.
  5. The read-write and read-only grants on the listed schemas (plan §Security).
  6. `ALTER DEFAULT PRIVILEGES FOR ROLE <master>, <each read-write role>[, <role>_clone] IN SCHEMA ...` for
     tables, sequences and functions. `<master>` is a template variable set from
     `aws_rds_cluster.main.master_username` (passed in by T026), never a literal, because a restored
     snapshot keeps its own master username.
  7. `setup_config.additional_sql_statements`.
- [X] T025 [P] Create `templates/run-setup.sh` (POSIX sh, `set -eu`). It:
  - reads `CLUSTER_ARN`, `SECRET_ARN`, `DATABASE`, `REGION` and `SQL_B64` from the environment
  - runs `aws rds wait db-cluster-available`
  - decodes the SQL in memory, without writing a temporary file, and splits it on the template delimiter
  - runs `aws rds-data execute-statement` for each statement, with exponential backoff (2 s doubling, up to
    5 minutes in total) on `DatabaseResumingException`, `StatementTimeoutException`, `ThrottlingException`
    and `ServiceUnavailableError`
  - exits non-zero on any other error, printing the failing statement index but not its text when the text
    contains `PASSWORD`
- [X] T026 Create `setup.tf` (FR-016–FR-018):
  - `local.setup_sql = templatefile("${path.module}/templates/setup.sql.tftpl", ...)`, passing
    `master_username = aws_rds_cluster.main.master_username` together with the users, schemas, extensions and
    statements
  - `terraform_data.setup`, with `count = local.setup_requested ? 1 : 0` and
    `triggers_replace = [sha256(local.setup_sql), aws_rds_cluster.main.cluster_resource_id]`
  - a `local-exec` provisioner running `sh ${path.module}/templates/run-setup.sh` with the environment
    variables from T025. `DATABASE` is the initial database, or `postgres`.
  - `depends_on` the cluster instances
- [X] T027 Update `outputs.tf` (FR-028): `cluster_id`, `cluster_arn`, `cluster_resource_id`, `writer_endpoint`,
  `reader_endpoint`, `port`, `security_group_id`, `master_secret_arn`, `kms_key_arn`, `app_user_connect_arns`,
  `human_user_connect_arns`, `password_user_secret_arns`, `alarm_topic_arn`, `engine_version_actual`,
  `subnet_ids`, `vpc_id` and `monthly_cost_estimate` (existing). Each output returns an empty value when
  `enabled = false`.

**Checkpoint**: run `terraform validate` at the root and in `modules/password-rotator`, then
`terraform plan` on `examples/defaults`. The cluster, one serverless instance and no setup resources must be
planned.

---

## Phase 4: Application Tier (Observability, Compliance, Proxy)

**Purpose**: alarms, monitoring defaults, opt-in audit logging, and the RDS Proxy submodule

- [X] T028 [P] Extend `alarms.tf` (FR-022):
  - encrypt `aws_sns_topic.alarms` with the module key
  - add `aws_cloudwatch_metric_alarm` resources, all with `alarm_actions` and `ok_actions` set to the
    effective topic ARN and thresholds overridable through `alarms_config`:
    - `cpu` for each provisioned instance (CPUUtilization > 80%, 3 of 5 one-minute periods)
    - `acu` for each serverless instance (ACUUtilization > 90%)
    - `memory` for each instance (FreeableMemory < 256 MiB)
    - `connections` for each instance (anomaly band 2)
    - `local_storage` for each instance (FreeLocalStorage < 2 GiB)
    - `replica_lag` on the cluster (AuroraReplicaLagMaximum > 2000 ms, only when readers exist)
  - add availability notifications: `aws_db_event_subscription.cluster` (`source_type = "db-cluster"`, this
    cluster; categories `failover`, `failure`, `notification`, `maintenance`) and
    `aws_db_event_subscription.instances` (`source_type = "db-instance"`, every cluster instance; categories
    `availability`, `failover`, `failure`, `low storage`, `recovery`, `restoration`), both sending to the
    effective topic ARN and created whenever alarms are on
- [X] T029 [P] Update the template's `alarms_config` defaults and validation in `variables.tf` to add threshold
  overrides (`cpu_percent`, `acu_percent`, `freeable_memory_bytes`, `free_local_storage_bytes`,
  `replica_lag_ms`, `connections_band_width`), keeping `enabled`, `create_sns_topic` and `sns_topic_arn`
- [X] T030 Create `modules/proxy/variables.tf`, `iam.tf`, `network.tf`, `main.tf` and `outputs.tf`
  (FR-025–FR-027):
  - **Inputs**: `enabled`, `name_prefix`, `cluster_id`, `cluster_resource_id`, `cluster_security_group_id`,
    `subnet_ids`, `vpc_id`, `kms_key_arn` (log encryption only), `iam_user_names`,
    `reader_endpoint_enabled`, `allowed_security_group_ids`, `allowed_cidr_blocks`, `log_retention_days`, and
    `pool_config` (default `idle_client_timeout = 1800`, `connection_borrow_timeout = 120`,
    `max_connections_percent = 80`, `max_idle_connections_percent = 40`,
    `session_pinning_filters = ["EXCLUDE_VARIABLE_SETS"]`), `tags`
  - **IAM**: a role trusted by `rds.amazonaws.com`, allowed only `rds-db:connect` on the cluster dbuser ARNs
    for `iam_user_names`. No Secrets Manager or KMS permissions.
  - **Network**: a proxy security group (ingress 5432 from the consumer's lists, egress 5432 to the cluster
    security group) and an `aws_vpc_security_group_ingress_rule` on the cluster security group admitting the
    proxy security group
  - **Logs**: `aws_cloudwatch_log_group` `/aws/rds/proxy/${name_prefix}-proxy`, KMS-encrypted
  - **Proxy**: `aws_db_proxy` with `require_tls = true` and `default_auth_scheme = "IAM_AUTH"` and no `auth`
    blocks, per T004. Password users are not supported through the proxy (FR-026); the README says they
    connect directly to the cluster endpoints
  - `aws_db_proxy_default_target_group` with `pool_config`
  - `aws_db_proxy_target` for the cluster
  - `aws_db_proxy_endpoint` with `target_role = "READ_ONLY"` when `reader_endpoint_enabled`
  - **Outputs**: `proxy_arn`, `proxy_endpoint`, `proxy_reader_endpoint`, `security_group_id`
- [X] T031 Confirm in `main.tf` and `cloudwatch.tf` that `compliance_config.audit_logging_enabled` enables
  pgAudit from end to end (FR-024): the preload library (T007), the parameters (T015), `CREATE EXTENSION
  pgaudit` (T024) and the postgresql log export. Also confirm that `compliance_config.log_retention_days` and
  `backup_retention_days` override the environment defaults in `locals.tf`

**Checkpoint**: run `terraform validate` at the root and in `modules/proxy`, then `terraform plan` on
`examples/complete`. Alarms and audit parameters must be planned for Production.

---

## Phase 5: Companion Submodules (Principle X)

**Purpose**: keep the deployer permissions and cost estimation in step with every new resource

- [X] T032 [P] Update `modules/deployer/locals.tf` and `modules/deployer/main.tf` with least-privilege policies
  (FR-029), split into purpose-keyed policies under the managed policy size limit, and set `module_short_name`
  to `"pgaurora"`. The policies cover:
  - **RDS**: create, modify and delete for the cluster, instance, parameter groups, subnet group, proxy,
    proxy target group and proxy endpoint; event subscriptions (`rds:CreateEventSubscription`,
    `ModifyEventSubscription`, `DeleteEventSubscription`, `AddSourceIdentifierToSubscription`,
    `RemoveSourceIdentifierFromSubscription`); tagging; describe actions; `rds:RestoreDBClusterFromSnapshot`
  - **Data API**: `rds-data:ExecuteStatement` and `rds-data:BatchExecuteStatement`, scoped to
    `${name_prefix}*` clusters
  - **Secrets Manager**: actions on `${name_prefix}/*` and `rds!cluster-*` secrets, including
    `GetRandomPassword`, `RotateSecret` and `PutSecretValue`
  - **KMS**: create, manage and alias the key, plus grants
  - **EC2**: security groups and rules, and VPC, subnet and SG describe actions
  - **CloudWatch Logs and alarms**, and **SNS**
  - **IAM**: create and pass the monitoring and proxy roles; `iam:PassRole` limited to
    `rds.amazonaws.com` and `monitoring.rds.amazonaws.com`
  - **Rotator stack**: `serverlessrepo:CreateCloudFormationTemplate`, `GetCloudFormationTemplate`,
    `GetApplication`; `cloudformation:*Stack*` and `*ChangeSet*` on `serverlessrepo-${name_prefix}*`; and the
    Lambda and IAM actions the application template creates
  - **Pricing**: `pricing:GetProducts`
- [X] T033 [P] Update `modules/cost-estimation/variables.tf`, `main.tf`, `locals.tf` and `outputs.tf`
  (FR-030), adding `aws_pricing_product` lookups and inputs for:
  - Aurora PostgreSQL provisioned instance hours by class
  - Serverless v2 ACU-hours (Standard and I/O-Optimized)
  - storage GB-month (Standard and I/O-Optimized), using `expected_storage_gb`
  - I/O requests for Standard, using `expected_io_requests_per_month`
  - backup storage beyond the free allowance
  - Performance Insights (free tier at 7 days)
  - Secrets Manager secrets
  - Lambda requests and duration for the rotator
  - RDS Proxy vCPU or ACU hours (with the 8-ACU minimum for serverless)
  - CloudWatch Logs ingestion

  The output is an itemized breakdown. Validate every pricing filter in at least `us-east-1`, `us-west-2` and
  `eu-west-1`, using the `generate-cost-estimation-module` skill workflow.
- [X] T034 Update `cost-estimation.tf` to pass the instance class and count, compute model, ACU range,
  `io_optimized`, the expected storage and I/O inputs (new optional `cost_estimation_config` fields),
  password-secret count, rotator presence, and the proxy flag and sizing into `module "pricing"`

**Checkpoint**: run `terraform validate` in `modules/deployer` and `modules/cost-estimation`.

---

## Phase 6: Examples & Tests

**Purpose**: plan-only contract tests and mock-based logic tests (FR-027, spec Success Criteria → Code
Validation)

- [X] T035 [P] Update `examples/defaults/main.tf`, `variables.tf`, `outputs.tf` and `terraform.auto.tfvars`:
  minimal inputs, `environment_type = "Development"`, no users and no extensions
- [X] T036 [P] Update `examples/complete/main.tf`, `variables.tf`, `outputs.tf` and `terraform.auto.tfvars`:
  - `environment_type = "Production"`, `size_category = "32G"`, `io_optimized = true`, `database_name = "app"`
  - one IAM read-write app user, one IAM read-only app user and one password read-write app user
  - one human user with read-write access and one with the default access
  - extensions `pgvector` (alias), `postgis` and `pg_stat_statements`
  - audit logging, alarms with a module-created topic, and an extra cluster parameter
- [X] T037 [P] Create `examples/proxy/` (`main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`,
  `terraform.auto.tfvars`, `README.md`): a UAT cluster with one reader, plus `module "proxy"` wired from the
  root outputs, with two IAM users (one read-write, one read-only). The proxy example has no password users,
  because the proxy supports IAM only
- [X] T038 [P] Create `examples/password-rotator/` (`main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`,
  `terraform.auto.tfvars`, `README.md`): a cluster plus a standalone `module "password_rotator"` and a
  consumer-managed `aws_secretsmanager_secret_rotation`
- [X] T039 [P] Update `test/defaults_test.go`. Its plan must contain `module.main.aws_rds_cluster.main[0]`,
  exactly one `aws_rds_cluster_instance`, `serverlessv2_scaling_configuration` with `min_capacity = 0`, and no
  `terraform_data.setup`, `password_rotator` or alarm resources
- [X] T040 [P] Update `test/complete_test.go`. Its plan must contain 2 instances, `storage_type = "aurora-iopt1"`,
  `deletion_protection = true`, the alarms, both `aws_db_event_subscription` resources, `terraform_data.setup`, the password-rotator stack, one password
  secret plus its rotation, and a cluster parameter group containing `pgaudit` and `pg_stat_statements`
- [X] T041 [P] Create `test/proxy_test.go`: plan `examples/proxy` and check for `aws_db_proxy` with
  `require_tls = true`, the read-only `aws_db_proxy_endpoint`, and the proxy ingress rule on the cluster
  security group
- [X] T042 [P] Create `test/password_rotator_test.go`: plan `examples/password-rotator` and check for the
  `aws_serverlessapplicationrepository_cloudformation_stack` with the pinned `semantic_version`
- [X] T043 [P] Create `tests/environment_defaults.tftest.hcl` with `mock_provider "aws"` and one `run` block
  per environment type. Each asserts the compute model, reader count, backup retention, deletion protection,
  `apply_immediately`, log retention, monitoring interval and alarm creation against plan §Environment
  Configuration. Add one run for `None` with explicit config values.
- [X] T044 [P] Create `tests/snapshot_restore.tftest.hcl` with mock data sources:
  - a supported-major snapshot plans with a null `database_name`, `manage_master_user_password = true` and
    the module KMS key
  - a major-13 snapshot fails the precondition (`expect_failures`)
  - a snapshot whose master username is `dladmin` renders setup SQL whose `ALTER DEFAULT PRIVILEGES FOR ROLE`
    names `dladmin`, not `postgres`
- [X] T045 [P] Create `tests/validation.tftest.hcl` with `expect_failures` cases for:
  - an unsupported engine major (14)
  - an unknown size category
  - an invalid user name
  - an unknown extension
  - `reader_count = 16`
  - conflicting `encryption_config`
  - MissionCritical with subnets in only 2 AZs
- [X] T046 [P] Create `tests/setup_sql.tftest.hcl` to check the rendered SQL:
  - an empty user, extension and statement set gives `setup_requested = false` and
    `enable_http_endpoint = false`
  - password users produce the `_clone` roles and no `rds_iam` grant
  - human users default to read-only grants
  - `ALTER DEFAULT PRIVILEGES` is present for each schema
  - `CREATE EXTENSION IF NOT EXISTS "vector"` is generated for the `pgvector` alias
- [X] T047 Update `test/main_test.go` helpers (`generateTestName`, `getBaseTerraformOptions`,
  `getRetryableErrors`) for the new examples, and add a `test-unit` target running `terraform test` to the
  `Makefile`, included in `make validate`

**Checkpoint**: `make check`, `terraform test` (mock-based, no AWS credentials) and `make test`
(plan-only Terratest; needs read-only AWS credentials for data sources) all pass.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: documentation, formatting, scanning and final validation

- [X] T048 [P] Rewrite `README.md`:
  - replace the placeholder Features list
  - remove the "Multi-Cloud Support" claim
  - document the size categories, the environment defaults table, password vs IAM users, extensions (the
    allowlist and the reboot needed for preload libraries), snapshot restore and the section "Restoring
    snapshots from older major versions", Data API setup prerequisites (AWS CLI v2, POSIX shell, WSL/Git Bash
    on Windows), the rotator's network requirement (a Secrets Manager endpoint or NAT), and the proxy
    submodule
  - document the key policy statements needed when bringing your own key, and `SET ROLE` guidance for
    password-user migrations
- [X] T049 [P] Write `modules/password-rotator/README.md` and `modules/proxy/README.md`, each covering purpose,
  usage, inputs and outputs, and the pinned application version (rotator) or the auth modes (proxy)
- [X] T050 [P] Replace the placeholder "Components" section in `AGENTS.md` with the cluster, password-rotator,
  proxy, deployer and cost-estimation components and their key requirements
- [X] T051 [P] Update the CI/CD deployer section of `AGENTS.md`: the deployer now covers the root module,
  password-rotator and proxy, including the rotator's Serverless Application Repository and CloudFormation
  permissions
- [X] T052 Run `make format` and `make docs` to regenerate the terraform-docs sections in `README.md`,
  `modules/*/README.md` and `examples/*/README.md`
- [X] T053 Run `make lint` (TFLint with the AWS ruleset) and fix all findings across the root module,
  `modules/*` and `examples/*`
- [X] T054 Run Checkov as CI does (`checkov --framework terraform --directory . --skip-check CKV_AWS_144`) and
  fix all high and critical findings. Document any new skip, with its reason, inline in the affected `.tf` file
- [X] T055 Grep the plan JSON of `examples/complete` (`terraform show -json`) and the files the module writes
  for any password or secret value, to confirm the security criterion that no credentials appear in state,
  plan output or files the module writes. Record the result in
  `specs/001-aurora-postgresql-cluster/checklists/requirements.md`
- [X] T056 Run `make pre-commit` and `make validate`, which must pass end to end, and update
  `specs/001-aurora-postgresql-cluster/plan.md` "Implementation notes" with any deviations found during
  implementation

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: no dependencies. T002–T005 are research and spec-alignment tasks that can run in
  parallel with T006–T010. T006 → T007 → T008 run in sequence, because locals reference variables and data
  sources reference locals.
- **Phase 2 (Network & Security Foundation)**: depends on Phase 1. It blocks all cluster resources.
- **Phase 3 (Compute & Data)**: depends on Phase 2. The order within the phase is:
  - T015 (parameter groups) → T016 (cluster) → T017 (preconditions) → T018 (instances)
  - T019 → T020 depend on T016 (cluster resource ID and master secret ARN)
  - T021 (rotator submodule) can start once Phase 2 is done, in parallel with T015–T018
  - T024 and T025 (templates) can run in parallel with T015–T021
  - T026 (setup) depends on T018, T019, T024 and T025
  - T022 (rotation wiring) depends on T020, T021 and T026
  - T023 depends on T016 and T003
  - T027 (outputs) comes last in the phase
- **Phase 4 (Application)**: depends on Phase 3. T028 and T029 can run in parallel. T030 (proxy) depends on
  T027's outputs and T004. T031 depends on T015 and T024.
- **Phase 5 (Companions)**: depends on Phases 3–4, because the resource set must be final. T032 and T033 can
  run in parallel, and T034 depends on T033.
- **Phase 6 (Examples & Tests)**: depends on Phases 3–5. T035–T046 can all run in parallel (different files).
  T047 comes last.
- **Phase 7 (Polish)**: depends on Phase 6. T048–T051 can run in parallel, then T052 → T053 → T054 → T055 →
  T056 in sequence.

### Dependency Graph

```text
T001 ─┬─ T006 → T007 → T008 ─┬─ T011 ─┐
      ├─ T002 ───────────────┼────────┼──────────────── T021 ─┐
      ├─ T003 ───────────────┼────────┼──── T023               │
      ├─ T004 ───────────────┼────────┼──────────────────────── T030
      ├─ T005, T009, T010    ├─ T012 ─┤                        │
                             ├─ T013 ─┼─ T015 → T016 → T017 → T018 ─┐
                             └─ T014 ─┘          └─ T019 → T020 ─┐  │
                                       T024, T025 ───────────── T026 ─┴─ T022 → T027
T027 → {T028, T029, T030, T031} → {T032, T033 → T034} → {T035..T046} → T047
     → {T048..T051} → T052 → T053 → T054 → T055 → T056
```

### Parallel Opportunities

- **Phase 1**: T002, T003, T004, T005, T009 and T010 can run together, alongside the T006 → T007 → T008 chain.
- **Phase 2**: T011, T012, T013 and T014 each touch a different file.
- **Phase 3**: T021 (rotator submodule), T024 (SQL template) and T025 (runner script) can be built while the
  cluster chain T015 → T018 is in progress.
- **Phase 4**: T028 and T029, and T030 once its inputs exist.
- **Phase 5**: T032 (deployer) and T033 (cost estimation).
- **Phase 6**: all four examples and eight test files (T035–T046).
- **Phase 7**: all four documentation tasks (T048–T051).

### Validation Checkpoints

| After | Command | Pass condition |
|---|---|---|
| Phase 1 | `terraform init -backend=false && terraform validate` (root) | Contract, locals and data sources are valid |
| Phase 2 | `terraform validate`; `terraform plan` on `examples/defaults` | Subnet group, security group, key and log group planned |
| Phase 3 | `terraform validate` (root, password-rotator); plan `examples/defaults` | Cluster and one serverless instance; no setup or rotator |
| Phase 4 | `terraform validate` (root, proxy); plan `examples/complete` | Alarms, pgAudit and setup planned for Production |
| Phase 5 | `terraform validate` (deployer, cost-estimation) | Policies and pricing lookups are valid |
| Phase 6 | `make check`, `terraform test`, `make test` | All plan-only and mock tests pass |
| Phase 7 | `make pre-commit`, `make validate`, Checkov, the credential grep | No findings, no secrets in plan or state |

### Environment Order

`/iac.implement` writes code and runs plans only (`terraform apply` is out of scope). Plans and tests are
checked in this order:

1. Ephemeral, Development and Testing, through `examples/defaults` and the mock matrix
2. UAT, through `examples/proxy`
3. Production, through `examples/complete`
4. MissionCritical, through the mock matrix and the 3-AZ precondition

---

## Implementation Strategy

1. Finish Phase 1, including the verifications T002–T004, so the provider floor, the rotation application
   version and the proxy auth design are settled before any code depends on them.
2. Build Phases 2 and 3 to reach a working cluster with users and setup. This is the minimum releasable core.
   Validate at each checkpoint.
3. Add the Phase 4 observability, compliance and proxy work.
4. Bring the companions up to date (Phase 5) before writing tests, so the deployer and pricing reflect the
   final resource set.
5. Write the examples and tests (Phase 6), then polish (Phase 7).

---

## Notes

- [P] tasks touch different files and have no data dependency within their phase.
- Each task names the spec FR or plan section it implements, so that `/iac.analyze` and `/iac.converge` can
  trace it.
- Do not run `terraform apply` or `terraform destroy` as part of these tasks. Applied validation (the
  performance and operational success criteria) is a separate, deliberate step in a test account.
- Track execution in beads with the `iac-tasks-to-beads` skill, following CLAUDE.md. Do not add markdown TODO
  lists elsewhere.
