---

description: "Task list for Change Data Capture (CDC) Support"
---

# Tasks: Change Data Capture (CDC) Support

**Input**: Design documents from `/specs/002-cdc-streaming/`. These are spec.md (Revision 3), plan.md
(enriched), research.md, architecture.md, modules.md and quickstart.md.

**Organization**: tasks are grouped by tier, in dependency order: Setup & Spikes → Network & Security
Foundation → Compute & Data → Application (Observability) → Companion Submodules → Examples & Tests →
Polish.

## Format: `[ID] [P?] Description`

- **[ID]**: sequential task number, in execution order
- **[P]**: can run in parallel with the other [P] tasks in the same phase (different files, no data
  dependency)
- Every description names the exact file or files it changes

## Path Conventions

- The root module is at the repository root. There is no `iac/` directory.
- New submodules:
  - `modules/cdc-kinesis-delivery/` (internal)
  - `modules/cdc-dms/`
  - `modules/cdc-debezium/`
- New examples: `examples/cdc-external/`, `examples/cdc-dms/`, `examples/cdc-debezium/`
- Tests:
  - `test/` holds Terratest plan-only tests.
  - `tests/` holds `terraform test` files with mock providers. Mock providers reject any configuration that
    contains an ephemeral resource from a mocked provider, so keep `random` unmocked, as the existing
    tests do.
- References:
  - FR-### refers to spec.md.
  - "Plan §X" refers to a plan.md section.
  - "Arch §N" refers to architecture.md.
  - "Mod §N" refers to modules.md.
- **Spikes** (T004–T008) need a sandbox AWS account and an applied resource. Do not run
  `terraform apply` or `terraform destroy` without the user's explicit approval. Spike results are
  recorded in plan.md before the dependent tasks start.

---

## Phase 1: Setup & Spikes

**Purpose**: provider constraints, the `cdc_config` contract and its defaults, and the verifications
that decide fallbacks F1–F3

- [X] T001 Update `versions.tf`:
  - add `awscc = { source = "hashicorp/awscc", version = ">= 1.112, < 2.0" }` to `required_providers`
  - add a comment that awscc is used only for `awscc_kinesis_channel` (Plan §Technical Context)
- [X] T002 Add the `cdc_config` variable to `variables.tf`, with the exact shape in Plan §Environment
  Configuration and the validation rules in Mod §1:
  - `mode` is one of `none`, `external`, `dms` or `debezium`
  - `table_bucket_arn` is required for `dms` and `debezium` and must be null otherwise, and must match the
    s3tables bucket ARN pattern
  - `tables.tables` entries are `schema.table`, and all identifiers are valid
  - `data_freshness_seconds` is between 300 and 900
  - `stream_retention_hours` is between 24 and 8760
  - `namespace` and `table_name` match `^[a-z0-9_]{1,255}$`
  - `external_sources` is only for `external`; `dms.*` only for `dms`; `debezium.*` only for `debezium`
  - `external_sources.cidr_blocks` excludes `0.0.0.0/0`
  - `debezium.image_repository_prefix` is required when `create_pull_through_cache_rule = false`
  - `debezium.redeploy_schedule` matches `^(rate|cron)\(`

  The default is `{}`, so `mode = "none"` gives no plan diff against v0.1.0 (FR-001).
- [X] T003 Add the CDC defaults to the environment map in `locals.tf`, and add resolved `cdc_*` locals:
  - `cdc_enabled`, `cdc_pipeline` (`dms` or `debezium` or null)
  - `cdc_wal_keep_size_mb`: 10/50/200 GiB by tier (Plan §Environment Configuration)
  - `cdc_stream_retention_hours`: 24 for Baseline, 168 for UAT and above
  - `cdc_alarms_enabled`: on for Production and MissionCritical only
  - `cdc_dms_instance_class` by tier and size category, and `cdc_dms_multi_az`
  - `cdc_debezium_cpu` and `cdc_debezium_memory`: 512/1024, 1024/2048, 1024/2048, 2048/4096
  - `cdc_publication_name = "${replace(var.name_prefix, "-", "_")}_cdc"`
  - `cdc_namespace` and `cdc_table_name`, which defaults to `cdc_raw_<mode>` (Arch §6)
  - `cdc_region_account` from `data.aws_region` and `data.aws_caller_identity`, for the bucket ARN check
    (add the data sources in `dependencies.tf` if they are missing)
- [ ] T004 [P] **Spike S1 (row-image typing)**. In a sandbox account, with an AWS CLI script kept in the
  session scratchpad and not committed, check how mixed-type row values land in a Kinesis channel table:
  1. Create an on-demand Kinesis stream, a Glue registry and a JSON schema, a DLQ bucket, a table-bucket
     namespace and a Kinesis channel.
  2. Register the schema with the row-image fields as `object` with `additionalProperties`. Try
     `{"type":"string"}` first, then an untyped `additionalProperties`.
  3. Put records that mix int, numeric-as-string, boolean, null, text and nested JSON values.
  4. Query the result in Athena, and record which variant lands every record with readable values.

  Record the outcome in a new "Implementation notes" section of `specs/002-cdc-streaming/plan.md`. If no
  variant passes, stop and ask the user to approve fallback F1. Delete the sandbox resources afterwards.
- [ ] T005 [P] **Spike S2 (DMS metadata mapping)**. Using the same sandbox stream, run a short DMS
  `full-load-and-cdc` task against a sandbox Aurora PostgreSQL cluster, with the target settings in
  Plan §Compute (`json-unformatted`, transaction details, `use_large_integer_value`,
  `BeforeImageSettings.FieldName = before_image`). Capture sample records, then decide and record in
  plan.md "Implementation notes":
  - how hyphenated metadata keys map to S3 Tables columns: either the schema declares underscore names
    that the channel matches, or a DMS `rename` transformation is needed
  - whether nested `metadata.timestamp` can be the `TIME_HOUR` source, or a top-level `capture_ts` is
    added by an `add-column` transformation
  - the exact `metadata` field names that transaction details add (commit timestamp, log position)
- [ ] T006 [P] **Spike S2b (DMS Kinesis hostname)**. In the T005 run, use private subnets with only a
  `kinesis-streams` interface endpoint (private DNS) and no NAT. Confirm that DMS 3.6.x writes when
  `extra_connection_attributes = "KinesisEndpointOverride=https://kinesis.<region>.amazonaws.com"` is set,
  and fails without it. Record the result in plan.md "Implementation notes".
- [ ] T007 [P] **Spike S3 (Debezium Server image)**. Inspect `quay.io/debezium/server` at the
  3.8.0.Final tag and confirm:
  - the manifest digest, and whether a `linux/arm64` image is published
  - that `lib/` contains `debezium-storage-jdbc`, the Kinesis sink and `connect-transforms`
    (`TimestampConverter`)
  - whether `curl` or `wget` exists for a health check

  Then run it once in a sandbox ECS Fargate task against the sandbox cluster, configured only by
  environment variables (Plan §Compute, debezium), and confirm:
  - dynamic keys such as `DEBEZIUM_TRANSFORMS_ROUTE_TOPIC_REGEX` take effect
  - offsets persist in `debezium_cdc.offsets`
  - a forced redeploy resumes with no snapshot
  - after an alternating-users rotation and a redeploy, the task connects as the `_clone` user

  Record the digest, architecture, health-check command and the F2/F3 decisions in plan.md
  "Implementation notes".
- [ ] T008 Record the spike outcomes. Update the raw schema rows in `specs/002-cdc-streaming/architecture.md`
  §3, and resolve each `†` marker, using the results of T004–T007. If a fallback (F1, F2 or F3) was
  chosen, add it to plan.md Complexity Tracking. File a beads issue for any decision deferred to a later
  release.

**Checkpoint**: run `terraform init -backend=false && terraform validate` at the root, and run
`terraform test -filter=tests/validation.tftest.hcl`. Both must pass, with `cdc_config` defaulting to
`mode = "none"`.

---

## Phase 2: Network & Security Foundation

**Purpose**: cluster-side ingress and key grants, plus the security groups, endpoints and IAM of each
submodule. This tier blocks every pipeline resource.

- [X] T009 Add CDC ingress rules to `network.tf`:
  - In `external` mode, add one `aws_vpc_security_group_ingress_rule` on 5432 per entry in
    `cdc_config.external_sources.security_group_ids` and `.cidr_blocks`.
  - In pipeline modes, add one rule on 5432 from `module.cdc_dms[0].security_group_id` or
    `module.cdc_debezium[0].security_group_id`.
  - Give each rule a description and tags (FR-011, FR-018).
- [X] T010 Extend the key policy in `kms.tf` with statements, active only when `cdc_enabled`, that let
  `dms.amazonaws.com`, `kinesis.amazonaws.com`, `ecr.amazonaws.com`, `logs.<region>.amazonaws.com` and
  `s3.amazonaws.com` use the key. Condition each on `kms:ViaService` (where it applies) and
  `aws:SourceAccount`. Use `aws_iam_policy_document` (Plan §Security).
- [X] T011 [P] Scaffold `modules/cdc-kinesis-delivery/`:
  - `versions.tf` (aws and awscc)
  - `variables.tf`, with every input in Mod §2 and validations for freshness, retention and names
  - `locals.tf`, with names, tags and module metadata tags
  - `outputs.tf`, with every output in Mod §2
  - a `README.md` stub that marks the module internal
- [X] T012 [P] Scaffold `modules/cdc-dms/`:
  - `versions.tf`
  - `variables.tf`, with every input in Mod §3 and validations
  - `locals.tf`, with env defaults for the instance class, Multi-AZ, storage and the pinned DMS engine
    version
  - `outputs.tf`
  - a `README.md` stub
- [X] T013 [P] Scaffold `modules/cdc-debezium/`:
  - `versions.tf`
  - `variables.tf`, with every input in Mod §4. Validate that `engine.extra_properties` keys match
    `^[a-z0-9.]+$` and don't override the managed keys (credentials, `sink.*`, `offset.*`, `format.*`).
  - `locals.tf`, with the pinned image tag and digest from T007, CPU and memory defaults, and
    `repository_prefix = "${var.name_prefix}-quay"`
  - `outputs.tf`
  - a `README.md` stub
- [X] T014 [P] Create `modules/cdc-dms/network.tf`:
  - SG `<prefix>-cdc-dms` with no ingress. Egress on 5432 to the cluster SG, and on 443 to the endpoint SG,
    or to `0.0.0.0/0` when `create_vpc_endpoints = false`.
  - Endpoint SG `<prefix>-cdc-dms-endpoints`, admitting 443 from the pipeline SG.
  - Interface endpoints `secretsmanager` and `kinesis-streams`, with private DNS, when
    `create_vpc_endpoints`.
  - When `cluster_ingress = true` (standalone use), a 5432 ingress rule on the cluster SG.
- [X] T015 [P] Create `modules/cdc-debezium/network.tf`:
  - SG `<prefix>-cdc-debezium` with no ingress. Egress on 5432 to the cluster SG, on 443 to the endpoint
    SG or `0.0.0.0/0`, and on 443 to the S3 prefix list.
  - Endpoint SG.
  - Interface endpoints `secretsmanager`, `kinesis-streams`, `logs`, `ecr.api` and `ecr.dkr`, plus an S3
    gateway endpoint on the private route tables found through `data.aws_route_tables` filtered by subnet,
    when `create_vpc_endpoints`.
  - The optional `cluster_ingress` rule.
  - A precondition that Enhanced tiers have subnets in 2 or more AZs.
- [X] T016 [P] Create `modules/cdc-kinesis-delivery/iam.tf` with the channel role (trust
  `kinesis.amazonaws.com`, conditioned on `aws:SourceAccount`). Grant only:
  - `kinesis:DescribeStream*`, `GetRecords`, `GetShardIterator`, `ListShards` and `SubscribeToShard` on
    the stream
  - the S3 Tables create, put and get table and metadata actions on
    `<bucket>/namespace/<ns>`-scoped ARNs and `table/*` within the bucket
  - `glue:GetSchemaVersion` and `GetSchemaByDefinition` on the schema
  - `s3:PutObject` on the DLQ prefix
  - `logs:CreateLogStream` and `PutLogEvents` on its log group
  - `kms:GenerateDataKey*`, `Decrypt` and `DescribeKey` on the key
- [X] T017 [P] Create `modules/cdc-dms/iam.tf`:
  - `dms-access` role: `secretsmanager:GetSecretValue` on `source.secret_arn` and `kms:Decrypt`
  - `dms-kinesis-target` role: `kinesis:PutRecord`, `PutRecords`, `DescribeStream` and
    `DescribeStreamSummary` on the stream, and `kms:GenerateDataKey`
  - `dms-vpc-role` and `dms-cloudwatch-logs-role`, with the AWS managed policies, only when
    `create_dms_service_roles`
- [X] T018 [P] Create `modules/cdc-debezium/iam.tf`:
  - task role: Kinesis `PutRecord`, `PutRecords`, `DescribeStream`, `DescribeStreamSummary` and
    `ListShards` on the stream, and `kms:GenerateDataKey`
  - execution role: `logs:CreateLogStream` and `PutLogEvents` on its log group;
    `secretsmanager:GetSecretValue` on the secret; `kms:Decrypt`; `ecr:GetAuthorizationToken`; and
    `ecr:BatchGetImage`, `GetDownloadUrlForLayer`, `BatchCheckLayerAvailability`,
    `BatchImportUpstreamImage` and `CreateRepository` on `repository/<prefix>-quay/*`
  - scheduler role: `ecs:UpdateService` on the service ARN

**Checkpoint**: run `terraform validate` at the root and in all three new submodules, then
`terraform plan` on `examples/defaults`. The plan must show no changes against the v0.1.0 resources.

---

## Phase 3: Compute & Data Tier

**Purpose**: database preparation, the shared delivery path, and both change producers

### Database preparation (root)

- [X] T019 Add logical replication parameters to the cluster parameter group in `parameter-groups.tf`,
  only when `cdc_enabled`:
  - `rds.logical_replication = 1`, applied `pending-reboot`
  - `max_replication_slots = 10` and `max_wal_senders = 10`
  - `max_slot_wal_keep_size = local.cdc_wal_keep_size_mb`
  - `wal_sender_timeout = 0`

  Consumer-supplied parameters can override all of these except `rds.logical_replication` (FR-005,
  FR-009).
- [X] T020 Add the internal `cdc_replicator` password user in `users.tf`, when `cdc_enabled`:
  - Merge it into the password-user set, with `access = "read_only"` and the schemas from
    `cdc_config.tables` (or all schemas in the database when `tables.all`), so the existing ephemeral seed,
    `secret_string_wo`, the alternating-users rotator call (`modules/password-rotator`) and the `_clone`
    role all apply unchanged (FR-007).
  - Reject a consumer user named `cdc_replicator` with a validation.
- [X] T021 Extend `templates/setup.sql.tftpl` and its inputs in `setup.tf`, when `cdc_enabled`. All
  statements must be idempotent and safe on restored snapshots:
  - `GRANT rds_replication TO cdc_replicator`
  - `CREATE PUBLICATION <name>` if it is missing, then on every run
    `ALTER PUBLICATION <name> SET TABLE ...`, or `SET TABLES IN SCHEMA ...`, or
    `FOR ALL TABLES` (the last needs a drop and recreate, guarded)
  - `ALTER PUBLICATION <name> SET (publish_via_partition_root = true)`
  - `debezium` only: `CREATE SCHEMA IF NOT EXISTS debezium_cdc AUTHORIZATION cdc_replicator`, with the
    schema left out of the publication

  When `cdc_config` changes, setup re-runs through its trigger hash (FR-008).
- [X] T022 [P] Add `tests/setup_sql.tftest.hcl` cases. Assert that the rendered SQL holds:
  - for `external`, the publication and the replication grant, with no `debezium_cdc` schema
  - for `debezium`, the `debezium_cdc` schema
  - for a table list given by schema, by table, and as all tables, the matching publication statements
  - for `none`, no CDC statements

### Shared delivery (`modules/cdc-kinesis-delivery`)

- [X] T023 Create `modules/cdc-kinesis-delivery/stream.tf`:
  - `aws_kinesis_stream`: `stream_mode_details { stream_mode = "ON_DEMAND" }`, `encryption_type = "KMS"`,
    `kms_key_id = var.kms_key_arn`, `retention_period = var.stream_retention_hours`, `data_tags`
  - `aws_kinesis_resource_policy`, granting read actions to `subscriber_principal_arns` when the list is
    not empty (FR-028)
- [X] T024 Create `modules/cdc-kinesis-delivery/storage.tf` with the DLQ bucket:
  - `aws_s3_bucket` named `<prefix>-cdc-dlq-<suffix>`
  - versioning, SSE-KMS with the parent key and a bucket key, and a 90-day expiration lifecycle
  - a public access block
  - a TLS-only bucket policy that also allows the channel role to write
  - Checkov skips `CKV_AWS_18` and `CKV2_AWS_62`, each with its reason
- [X] T025 Create `modules/cdc-kinesis-delivery/channel.tf`:
  - `aws_glue_registry` and `aws_glue_schema`, with `data_format = "JSON"`,
    `compatibility = "NONE"` and `schema_definition = var.schema_definition`
  - `aws_s3tables_namespace` (when `create_namespace`)
  - `aws_cloudwatch_log_group`, KMS-encrypted, with `log_retention_days`
  - `awscc_kinesis_channel`, configured as follows:
    - `stream_configuration_list`: the stream ARN and `record_format_type = "JSON"` with the schema
      version ARN
    - `s3_tables_destination_configuration`: freshness, a DLQ with an `errors/` prefix and the
      expected owner, and one table configuration (bucket, namespace, table, `ZSTD`, and
      `partition_spec` `TIME_HOUR` on `var.partition_source_column`)
    - `encryption_configuration` with the key
    - `logging_configuration.cloudwatch_logs`
    - tags converted to the awscc list form

  `depends_on` covers the role policy and the namespace.
- [X] T026 Create `modules/cdc-kinesis-delivery/cleanup.tf` with a destroy-time `terraform_data`. When
  `remove_table_on_destroy`, it runs `aws s3tables delete-table` for the namespace and table. The values
  it needs come from `input`, and the command must tolerate a table that doesn't exist (Plan §State
  Management).

### `dms` producer (`modules/cdc-dms`)

- [X] T027 Create `modules/cdc-dms/schemas/dms-raw.json`, the Glue JSON Schema from Arch §3 as finalized by
  T005/T008:
  - `metadata` is a required object holding the record and transaction fields
  - `data` and `before_image` are optional maps, typed per T004
  - the partition column is a date-time string
- [X] T028 Create `modules/cdc-dms/main.tf`:
  - `module "delivery"` (`../cdc-kinesis-delivery`), with
    `schema_definition = file("${path.module}/schemas/dms-raw.json")`, the partition column from T008,
    and `producer_role_arns` set to the DMS target role
  - `aws_dms_replication_subnet_group`
  - `aws_dms_replication_instance`: class, Multi-AZ, storage, `kms_key_arn`, `publicly_accessible = false`,
    the SG, `auto_minor_version_upgrade = true`, and the engine version pinned in locals
  - `aws_dms_certificate`, holding the RDS regional CA bundle fetched through the `http` data source from
    the documented trust-store URL. If the `http` provider isn't wanted, the root passes the bundle in
    instead; record which approach is used in the module README.
- [X] T029 Create `modules/cdc-dms/endpoints.tf`:
  - Source `aws_dms_endpoint`: `engine_name = "aurora-postgresql"`, `secrets_manager_arn` and
    `secrets_manager_access_role_arn`, `ssl_mode = "verify-full"` with the certificate, the database name,
    and `postgres_settings`:
    - `plugin_name = "pgoutput"`
    - `slot_name = "<prefix>_dms"`
    - `heartbeat_enable = true`, `heartbeat_frequency = 5`
    - the publication name in extra connection attributes (`PluginName=pglogical` is not used)
  - Target `aws_dms_endpoint`: `engine_name = "kinesis"`, with `kinesis_settings`:
    - the stream ARN and role
    - `message_format = "json-unformatted"`
    - `include_transaction_details`, `include_partition_value`, `include_null_and_empty` and
      `use_large_integer_value` set to true
    - `include_control_details` and `include_table_alter_operations` set to false

    When `create_vpc_endpoints`, also set
    `extra_connection_attributes = "KinesisEndpointOverride=https://kinesis.<region>.amazonaws.com"`
    (T006).
- [X] T030 Create `modules/cdc-dms/task.tf` with the `aws_dms_replication_task`:
  - `migration_type`: `full-load-and-cdc`, or `cdc` when `initial_snapshot = false`
  - `start_replication_task = true`
  - `table_mappings` built with `jsonencode` from `var.tables`: selection rules, plus any transformations
    decided in T008
  - `replication_task_settings` from `jsonencode`:
    - `BeforeImageSettings` with `FieldName` `before_image` and the column filter
    - `Logging.EnableLogging` true, with the standard component severities
    - `TargetMetadata.BatchApplyEnabled = false`
    - `FullLoadSettings.TargetTablePrepMode = "DO_NOTHING"`
  - `lifecycle.ignore_changes` on settings keys that DMS adds itself, if the provider shows a perpetual
    diff
- [X] T031 Create `modules/cdc-dms/slot.tf` with a destroy-time `terraform_data`. It uses the data API
  (`aws rds-data execute-statement`, with the cluster ARN and master secret ARN passed in through
  `source`) to run `SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots WHERE slot_name =
  '<prefix>_dms' AND NOT active`, so the slot is dropped after the task is deleted (FR-021). Add
  `cluster_arn` and `master_secret_arn` to `source` in `variables.tf`, with matching data API permissions
  in the README.

### `debezium` producer (`modules/cdc-debezium`)

- [X] T032 [P] Create `modules/cdc-debezium/schemas/debezium-raw.json`, the Glue JSON Schema from Arch §3
  as finalized by T007/T008:
  - `before` and `after` are maps
  - `source` is a struct, with lowercase property names
  - `op` is an enum
  - `ts_ms` is a date-time string and the partition source
  - `transaction` is an optional struct
- [X] T033 [P] Create `modules/cdc-debezium/image.tf`:
  - `aws_ecr_pull_through_cache_rule`, with prefix `local.repository_prefix` and upstream `quay.io`, when
    `create_pull_through_cache_rule`
  - `aws_ecr_repository_creation_template`, with `applied_for = ["PULL_THROUGH_CACHE"]`, KMS encryption
    with the parent key, immutable tags and a lifecycle policy that keeps 5 images
  - `local.image_uri = "<account>.dkr.ecr.<region>.amazonaws.com/<prefix>/debezium/server:<tag>@<digest>"`
- [X] T034 Create `modules/cdc-debezium/main.tf`:
  - `module "delivery"` (`../cdc-kinesis-delivery`), with the debezium schema, partition column `ts_ms`
    and the task role as producer
  - `aws_cloudwatch_log_group`, KMS-encrypted, with tier retention
  - `aws_ecs_cluster`, with `containerInsights` enabled for Production and MissionCritical only
- [X] T035 Create `modules/cdc-debezium/task.tf` with the `aws_ecs_task_definition`:
  - `FARGATE`, `awsvpc`, and `runtime_platform` (`LINUX`, `ARM64`, or `X86_64` per T007)
  - CPU and memory from locals; the task and execution roles
  - one container, `debezium-server`, with the image URI, `essential = true`, `awslogs` to the log group,
    a health check on `/q/health` if T007 found a tool for it, and `readonlyRootFilesystem` as T007
    decided
  - the environment list from Plan §Compute (debezium):
    - sink: type and region
    - source: connector class, writer host, port, database, `sslmode=require`, `pgoutput`, publication,
      `autocreate=disabled`, slot `<prefix>_debezium`, snapshot mode, heartbeat, topic prefix and decimal
      handling
    - offset store: JDBC class, URL and table
    - format: JSON with schemas disabled, for both key and value
    - transforms: `route` (`ByLogicalTableRouter`, regex `.*`, replacement set to the stream name) and
      `ts` (`TimestampConverter$Value`, `field=ts_ms`, `target.type=string`, an ISO 8601 format)
    - `DEBEZIUM_SINK_KINESIS_NULL_KEY=keyless`
    - any `engine.extra_properties`

    If T007 picked fallback F3, render these as one `DEBEZIUM_PROPERTIES` value instead, and set the
    container `command` per Plan §Fallbacks.
  - a `secrets` list, mapping `DEBEZIUM_SOURCE_DATABASE_USER`/`_PASSWORD` and
    `DEBEZIUM_SOURCE_OFFSET_STORAGE_JDBC_CONNECTION_USER`/`_PASSWORD` to `<secret_arn>:username::` and
    `<secret_arn>:password::`
  - no plaintext credential anywhere
- [X] T036 Create `modules/cdc-debezium/service.tf`:
  - `aws_ecs_service`: `desired_count = 1`, `launch_type = "FARGATE"`, the platform version `LATEST`
  - `deployment_minimum_healthy_percent = 0` and `deployment_maximum_percent = 100`, so no two tasks read
    the slot at once
  - `deployment_circuit_breaker { enable = true, rollback = true }`
  - `network_configuration`: subnets, SG and `assign_public_ip = false`
  - `propagate_tags = "SERVICE"`
  - `wait_for_steady_state = false`
- [X] T037 Create `modules/cdc-debezium/schedule.tf` with an `aws_scheduler_schedule` named
  `<prefix>-cdc-debezium-redeploy`:
  - `schedule_expression = var.redeploy_schedule` and `flexible_time_window { mode = "OFF" }`
  - target `arn:aws:scheduler:::aws-sdk:ecs:updateService`, with input `{"Cluster": ..., "Service": ...,
    "ForceNewDeployment": true}` and the scheduler role (FR-027)
- [X] T038 [P] Create `modules/cdc-debezium/slot.tf`, the same destroy-time slot drop as T031, for slot
  `<prefix>_debezium`, plus `DROP TABLE IF EXISTS debezium_cdc.offsets` so a later re-enable starts
  clean.

### Root wiring

- [X] T039 Create `cdc.tf`:
  - `module "cdc_dms"` (`count = local.cdc_pipeline == "dms" ? 1 : 0`) and `module "cdc_debezium"` (count
    likewise)
  - Pass the common inputs, `source` (cluster ID and ARN, writer endpoint, port, database,
    cluster SG, replicator secret ARN, master secret ARN, publication) and `network` (VPC, the
    NetworkTags subnets, `create_vpc_endpoints`), the KMS key, the bucket and the `delivery`, `alarms`
    and producer settings from the resolved locals.
  - Set `cluster_ingress = false`, because the root owns that rule (T009).
  - `depends_on` the setup `terraform_data`, so the publication, grants and schema exist before the
    producer starts.
- [X] T040 Add the FR-012 outputs from Mod §1 to `outputs.tf`. They are null when `mode = "none"`.
  Pipeline values use `one(module.cdc_dms[*].x)`, with `coalesce` across both modules.

**Checkpoint**: run `terraform validate` at the root and in all three submodules. Then run
`terraform plan` on `examples/defaults`, which must show no changes, and on `examples/cdc-dms` and
`examples/cdc-debezium` once Phase 6 exists. Those plans must include the parameter changes, the
stream, the channel and the producer, and no secret value in plan output.

---

## Phase 4: Application Tier (Observability)

**Purpose**: alarms and the metrics they watch (FR-010, FR-016, FR-018)

- [X] T041 Add CDC alarms to `alarms.tf`, created when `cdc_enabled && local.cdc_alarms_enabled` and
  routed to the module topic:
  - `OldestReplicationSlotLag` (writer instance) above 50% of the WAL cap
  - `TransactionLogsDiskUsage` above 75% of the WAL cap
- [X] T042 [P] Create `modules/cdc-kinesis-delivery/alarms.tf`, gated on `alarms.enabled`, with
  `AWS/Kinesis` alarms on dimensions `ChannelName` and `StreamName`:
  - `DeliveryToIceberg.DataFreshness` maximum above 900 s for 3 periods
  - `DeliveryToIceberg.FailedRowCount` sum above 0
  - `DeliveryToIceberg.DLQDeliverySuccess` sum above 0

  Add the `alarms` input to the module.
- [X] T043 [P] Create `modules/cdc-dms/monitoring.tf`:
  - `aws_cloudwatch_metric_alarm`s on `AWS/DMS` `CDCLatencySource` and `CDCLatencyTarget`, above
    `latency_threshold_seconds` (default 300)
  - an `aws_dms_event_subscription` for replication-task `failure` and `state change` events, routed to
    the topic
- [X] T044 [P] Create `modules/cdc-debezium/monitoring.tf`:
  - an `ECS/ContainerInsights` `RunningTaskCount` alarm below 1 for 5 minutes, only where Container
    Insights is on
  - for other tiers, an EventBridge rule on ECS task state change (`STOPPED` with a non-zero exit),
    targeting the topic when alarms are on
  - an SNS topic policy statement allowing `events.amazonaws.com`, added in the root `alarms.tf` through
    an output if needed

**Checkpoint**: run `terraform validate`. Then run `terraform plan` on `examples/cdc-dms` with
`environment_type = "Production"`: it must plan the slot, transaction-log, channel and DMS alarms.
With `Development`, it must plan no alarms.

---

## Phase 5: Companion Submodules (Principle X)

- [X] T045 [P] Update `modules/deployer` using the `generate-deployer-module` skill and the deppolicy MCP
  server:
  - add a `cdc_modes` input (list of `dms`/`debezium`)
  - add the `cdc-common`, `cdc-dms` and `cdc-debezium` policy documents from Mod §5 in
    `modules/deployer/main.tf`, scoped to `name_prefix`. Include Cloud Control
    (`cloudformation:CreateResource` and related) for `awscc_kinesis_channel`, `kinesis:*Channel*`,
    `iam:PassRole` for the channel, DMS, task, execution and scheduler roles, and the data API calls for
    the slot drop.
  - add outputs for the new policy ARNs
- [X] T046 [P] Update `modules/cost-estimation/variables.tf`, `main.tf` and `outputs.tf` using the
  `generate-cost-estimation-module` skill. Add these inputs:
  - `cdc_mode`
  - `cdc_expected_change_gb_per_day` (default 1)
  - `cdc_create_vpc_endpoints`
  - `cdc_dms_instance_class` and `cdc_dms_multi_az`
  - `cdc_debezium_cpu` and `cdc_debezium_memory`

  Add an `aws_pricing_product` for each line item in Mod §5 (writer floor, DMS instance and storage,
  Kinesis stream-hour, ingest, retention and channel delivery, Fargate ARM vCPU and GB, VPC endpoint
  hours × count × AZs, S3 Tables storage). Validate every filter in at least us-east-1, us-west-2 and
  eu-west-1 through the AWS MCP pricing API.
- [X] T047 Wire the new cost inputs in `cost-estimation.tf` from the resolved `cdc_*` locals. The writer
  floor is priced only when `cdc_enabled` and compute is on-demand (FR-006, FR-032).

**Checkpoint**: run `terraform validate` in `modules/deployer` and `modules/cost-estimation`. Then plan
`examples/cdc-dms` with the `aws.pricing` provider, and confirm the cost output itemizes every CDC line.

---

## Phase 6: Examples & Tests

- [X] T048 [P] Create `examples/cdc-external/` (`main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`,
  `README.md`): Development, `mode = "external"`, and one placeholder consumer SG created in the example.
- [X] T049 [P] Create `examples/cdc-dms/`: Development, an `aws_s3tables_table_bucket` created in the
  example, `mode = "dms"`, `tables.schemas = ["public"]` and `remove_tables_on_destroy = true`.
- [X] T050 [P] Create `examples/cdc-debezium/`: the same as T049, with `mode = "debezium"`.
- [X] T051 [P] Add `cdc_config = { mode = "external", external_sources = { security_group_ids =
  [<example SG>] } }` to `examples/complete/main.tf`, and document it in its README.
- [X] T052 [P] Add `tests/validation.tftest.hcl` cases that each expect a specific error:
  - an unknown mode
  - a pipeline mode without a bucket
  - `external` with a bucket
  - a bucket ARN from another region
  - freshness of 299 and 901
  - `external_sources` in `dms` mode
  - `0.0.0.0/0` in `external_sources`
  - a consumer user named `cdc_replicator`
  - `create_pull_through_cache_rule = false` without a prefix
- [X] T053 [P] Add `tests/environment_defaults.tftest.hcl` cases covering all six environment types for
  `dms` and `debezium`. Assert the WAL cap, stream retention, DMS class and Multi-AZ, Debezium CPU and
  memory, alarm gating, Container Insights, and that `min_capacity` and `seconds_until_auto_pause` are
  unchanged from `mode = "none"` (FR-006).
- [X] T054 [P] Create `tests/cdc_debezium.tftest.hcl` (mock aws and awscc, real random). Assert that:
  - the task definition has no `PASSWORD` in `environment`, and does have the four `secrets` entries
  - `deployment_maximum_percent = 100` and `deployment_minimum_healthy_percent = 0`
  - the schedule targets `ecs:updateService` with `ForceNewDeployment`
  - the image URI uses the cache prefix and the pinned digest
- [X] T055 [P] Create `tests/cdc_dms.tftest.hcl` (mock aws and awscc). Assert:
  - the `migration_type` toggle
  - `BatchApplyEnabled = false` and `FieldName = before_image`
  - `KinesisEndpointOverride` present only when endpoints are on
  - the target endpoint settings
- [X] T056 [P] Create `test/cdc_external_test.go`: plan-only Terratest on `examples/cdc-external`. Check
  the parameter group values, the publication in the rendered setup, the ingress rule, and no pipeline
  resources.
- [ ] T057 [P] Create `test/cdc_dms_test.go`: plan-only Terratest on `examples/cdc-dms`, for the root call
  and a standalone call of `modules/cdc-dms` (a test fixture under `test/fixtures/cdc-dms-standalone/`).
  Check the resource counts, that no secret appears in the plan JSON, and the channel table name
  `cdc_raw_dms`.
- [ ] T058 [P] Create `test/cdc_debezium_test.go`: the same checks as T057, for `examples/cdc-debezium`
  and `test/fixtures/cdc-debezium-standalone/`.
- [X] T059 [P] Create `test/cdc_none_test.go`. Plan `examples/defaults` and `examples/complete` with the
  module's v0.1.0 inputs, and assert zero CDC resources and an unchanged parameter group (FR-001).
- [X] T060 Add `test-cdc-external`, `test-cdc-dms` and `test-cdc-debezium` targets to `Makefile`, add the
  new examples to `check`, `plan-examples` and `destroy-examples`, and update `test/README.md`.

**Checkpoint**: `make check`, `make test-unit` (`terraform test`, no AWS credentials) and `make test`
(Terratest plan-only) all pass.

---

## Phase 7: Polish & Cross-Cutting Concerns

- [X] T061 [P] Write the CDC section of the root `README.md`:
  - a mode table
  - the scale-to-zero floor and its monthly cost (FR-006)
  - the reboot behavior (FR-005)
  - the WAL cap trade-off (FR-009)
  - `REPLICA IDENTITY FULL` guidance
  - data classification (Compliance)
  - the supported-region note
  - the AWS CLI runner requirement
  - a migration note on per-mode table names when switching modes
- [X] T062 [P] Add to `README.md` the per-mode column mapping and the `CREATE VIEW <namespace>.cdc_changes_v`
  definitions for both modes (FR-016). The views give common names `source_schema`, `source_table`, `op`
  (`read`/`insert`/`update`/`delete`), `after`, `before`, `commit_ts`, `log_position` and `capture_ts`.
  Validate each view against a sample table created during T004/T005.
- [X] T063 [P] Write `modules/cdc-dms/README.md` and `modules/cdc-debezium/README.md`, covering:
  - standalone usage and the prerequisites for a non-module cluster (a user with `rds_replication`, a
    publication, the `debezium_cdc` schema)
  - runbooks from Arch §5:
    - a slot invalidated by the WAL cap, and how to re-snapshot
    - DLQ triage
    - channel recreation after schema or partition changes
    - a manual redeploy
    - upgrading the pinned DMS engine or Debezium image
- [X] T064 [P] Mark `modules/cdc-kinesis-delivery/README.md` internal. Document its inputs and outputs for
  maintainers, and the immutability of service-managed tables.
- [X] T065 Run `make docs` (terraform-docs) for the root module and the three new submodules, then
  `make pre-commit` (fmt, validate, TFLint, docs). Fix every finding.
- [X] T066 Run Checkov on the root module and the new submodules. Keep only the skips listed in Plan
  §Security and Plan §Compute (`CKV_AWS_18`, `CKV2_AWS_62` and, if T007 requires it, `CKV_AWS_336`), each
  with its reason inline.
- [ ] T067 With user approval, run the quickstart.md §3 validation drills in a sandbox account against
  `examples/cdc-dms` and `examples/cdc-debezium`:
  - delivery
  - the idle 0.5 ACU floor
  - the stall drill
  - the rotation drill
  - a forced writer failover
  - a second plan shows no changes

  Then run the 1,000 changes/s load test from the spec's Performance Validation. Record results and any
  gaps in `specs/002-cdc-streaming/plan.md` "Implementation notes". File beads issues for any gap.
- [ ] T068 Update `specs/002-cdc-streaming/spec.md` and `plan.md` for anything the implementation
  changed, check every spec Success Criteria box that was verified, and file beads issues for deferred
  items: the Kafka-based `debezium` variant, fallback F2 if it was not needed, and the Aurora-to-S3 Tables
  `managed` mode.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1**: T001 → T002 → T003 run in sequence (locals read the variable). Spikes T004–T007 run in
  parallel with the T001–T003 chain. T008 depends on T004–T007.
- **Phase 2**: depends on T003. T009 and T010 edit root files and run in sequence or at once. T011–T018
  are all [P] (different files). T014–T018 need their module scaffold (T011–T013) first.
- **Phase 3**:
  - T019, T020 and T021 depend on T003; T022 depends on T021.
  - Delivery: T023 → T024 → T025 → T026.
  - DMS: T027 (needs T008) → T028 (needs T025) → T029 → T030 → T031.
  - Debezium: T032 (needs T008) and T033 can run at once, then T034 (needs T025) → T035 → T036 → T037,
    with T038 at any time.
  - The DMS and Debezium tracks can run in parallel.
  - T039 depends on T021, T031 and T038. T040 depends on T039.
- **Phase 4**: depends on Phase 3. T041 is in the root. T042, T043 and T044 can run in parallel.
- **Phase 5**: depends on Phase 4, because the resource set must be final. T045 and T046 can run in
  parallel, and T047 depends on T046.
- **Phase 6**: depends on Phase 5. T048–T059 can run in parallel, and T060 comes last.
- **Phase 7**: depends on Phase 6. T061–T064 can run in parallel, then T065 → T066 → T067 → T068.

### Dependency Graph

```text
T001 → T002 → T003 ─┬─ T009, T010
                    ├─ T011 ─ T016 ─┐
                    ├─ T012 ─ T014, T017 ─┐
                    ├─ T013 ─ T015, T018 ─┤
                    └─ T019, T020, T021 → T022
T004, T005, T006, T007 → T008 ─┬─ T027 ─┐
                               └─ T032 ─┤
T016 → T023 → T024 → T025 → T026        │
        T025 ─┬─ T028 → T029 → T030 → T031 ─┐
              └─ T033 → T034 → T035 → T036 → T037, T038 ─┤
T021 ───────────────────────────────────────────────── T039 → T040
T040 → T041, {T042, T043, T044} → {T045, T046 → T047} → {T048..T059} → T060
     → {T061..T064} → T065 → T066 → T067 → T068
```

### Parallel Opportunities

- **Phase 1**: the four spikes (T004–T007), alongside T001 → T003.
- **Phase 2**: the three scaffolds (T011–T013), then the five network and IAM files (T014–T018).
- **Phase 3**: the DMS track (T027–T031) and the Debezium track (T032–T038), once the delivery submodule
  (T023–T026) exists. T022 can run with either.
- **Phase 4**: the three submodule monitoring files (T042–T044).
- **Phase 5**: deployer (T045) and cost estimation (T046).
- **Phase 6**: four examples and eight test files (T048–T059).
- **Phase 7**: the four documentation tasks (T061–T064).

### Validation Checkpoints

| After | Command | Pass condition |
|---|---|---|
| Phase 1 | `terraform init -backend=false && terraform validate`; `terraform test -filter=tests/validation.tftest.hcl` | The contract is valid; `none` is the default; spikes are recorded |
| Phase 2 | `terraform validate` (root and 3 submodules); plan `examples/defaults` | No diff against v0.1.0 |
| Phase 3 | `terraform validate`; plan `examples/cdc-dms` and `examples/cdc-debezium` | Parameters, user, publication, stream, channel and producer planned, with no secret in the plan |
| Phase 4 | plan the CDC examples as Production and as Development | Alarms only where the tier calls for them |
| Phase 5 | `terraform validate` (deployer, cost-estimation); plan with pricing | The cost output itemizes every CDC line |
| Phase 6 | `make check && make test-unit && make test` | All green |
| Phase 7 | `make pre-commit`; Checkov; sandbox drills (T067, with approval) | No findings beyond the documented skips; the drills meet the SLOs |

### Environment Order

The examples default to Development. The sandbox drills (T067) run in this order:

1. Development (both pipeline modes)
2. UAT
3. Production, to verify Multi-AZ DMS, Container Insights and alarms

MissionCritical is checked by plan only, through T053.

## Implementation Strategy

1. **Spikes first (Phase 1)**. They decide the raw schemas and whether fallback F1, F2 or F3 is needed.
   If S1 fails, stop for the user's decision on F1 before writing any schema file.
2. **MVP increment**: Phases 1–3 for `external` only (T001–T022, T039 without pipelines, T040), plus T041,
   T048, T052 and T056. This alone is releasable as a MINOR version that adds database-side CDC.
3. **Second increment**: the shared delivery submodule and `dms` (T023–T031, T042–T043, T049, T055, T057).
4. **Third increment**: `debezium` (T032–T038, T044, T050, T054, T058).
5. **Close out** with companions, docs and drills (Phase 5 and Phase 7).

## Notes

- `[P]` tasks touch different files and have no data dependency on each other within the phase.
- Never commit spike scripts or sandbox state. Keep them in the session scratchpad.
- `terraform apply` and `terraform destroy` against any account need the user's explicit approval (spikes
  T004–T007 and drills T067).
- Commit after each phase checkpoint only when the user asks.
- When this file is loaded into beads (the `iac-tasks-to-beads` skill), each phase becomes a feature under
  one epic, and each phase blocks the next.
