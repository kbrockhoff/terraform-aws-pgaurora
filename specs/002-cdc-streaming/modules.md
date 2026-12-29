# Module Specifications: Change Data Capture (CDC) Support

**Feature**: `002-cdc-streaming` | **Date**: 2026-12-28 | **Plan**: [plan.md](./plan.md)

There are four interfaces:

- the root module's new `cdc_config` input and `cdc_*` outputs
- two public pipeline submodules, `modules/cdc-dms` and `modules/cdc-debezium`
- one internal submodule, `modules/cdc-kinesis-delivery`

Every module takes the template's common inputs `enabled`, `name_prefix`, `tags`, `data_tags` and
`environment_type`, and applies the module metadata tags.

## Dependency Graph

```text
root module
 ├── (all modes ≠ none) parameter group, cdc_replicator user → modules/password-rotator, setup SQL, alarms
 ├── mode = dms      → modules/cdc-dms      → modules/cdc-kinesis-delivery
 └── mode = debezium → modules/cdc-debezium → modules/cdc-kinesis-delivery
```

The root passes these to the pipeline submodule: the cluster identifier and ARN, the writer endpoint and
port, the database name, the cluster SG ID, subnet IDs and VPC ID, the KMS key ARN, the replicator secret
ARN, the publication name, the SNS topic ARN and the resolved settings. The submodule returns its SG ID,
which the root uses for the cluster ingress rule. Terraform sees no cycle, because the ingress rule is a
separate resource in the root that references the submodule output.

## 1. Root Module Additions

### Input `cdc_config`

| Attribute | Type | Default | Validation |
|---|---|---|---|
| `mode` | string | `"none"` | one of `none`, `external`, `dms`, `debezium` |
| `table_bucket_arn` | string | `null` | required when `mode` is `dms` or `debezium`, must be null otherwise. Must match `^arn:aws[a-z-]*:s3tables:<region>:<account>:bucket/.+$`, with the same region and account as the caller (checked against `data.aws_region` and `data.aws_caller_identity`). |
| `tables.schemas` | list(string) | `["public"]` | valid SQL identifiers |
| `tables.tables` | list(string) | `[]` | each `schema.table`, both valid identifiers |
| `tables.all` | bool | `false` | when true, `schemas` and `tables` are ignored |
| `initial_snapshot` | bool | `true` | |
| `wal_keep_size_gb` | number | env default (10 / 50 / 200) | 1–1024 |
| `external_sources.security_group_ids` | list(string) | `[]` | `sg-` prefix. Only for `external`. |
| `external_sources.cidr_blocks` | list(string) | `[]` | valid CIDR, not `0.0.0.0/0`. Only for `external`. |
| `namespace` | string | `replace(name_prefix, "-", "_")` | `^[a-z0-9_]{1,255}$` |
| `table_name` | string | `"cdc_raw_${mode}"` | `^[a-z0-9_]{1,255}$` |
| `data_freshness_seconds` | number | `300` | 300–900 |
| `stream_retention_hours` | number | env default (24 / 168) | 24–8760 |
| `subscriber_principal_arns` | list(string) | `[]` | IAM ARNs |
| `remove_tables_on_destroy` | bool | `false` | |
| `alarms_enabled` | bool | env default (on for Production and MissionCritical) | |
| `dms.instance_class` | string | env and size default | `^dms\.` |
| `dms.catalog_access` | string | `"lake_formation"` | `lake_formation` or `iam` (Firehose access to the table) |
| `dms.multi_az` | bool | env default | |
| `dms.create_dms_service_roles` | bool | `true` | |
| `debezium.image_tag` | string | module-pinned | |
| `debezium.cpu` / `debezium.memory` | number | env default | a valid Fargate combination |
| `debezium.create_pull_through_cache_rule` | bool | `true` | |
| `debezium.image_repository_prefix` | string | `null` | required when `create_pull_through_cache_rule = false` |
| `debezium.redeploy_schedule` | string | `"rate(7 days)"` | `^(rate|cron)\(` |

Cross-attribute checks are `validation` blocks on the variable: bucket presence or conflict, `dms.*` set
only for `dms`, `debezium.*` set only for `debezium`, and `external_sources` set only for `external`.

### Outputs (FR-012), null when `mode = "none"`

| Output | Description |
|---|---|
| `cdc_mode` | the active mode |
| `cdc_publication_name` | `<prefix>_cdc` |
| `cdc_replication_username` | `cdc_replicator` |
| `cdc_replication_secret_arn` | secret ARN (not sensitive, an ARN only) |
| `cdc_source_endpoint` | the writer endpoint and port to replicate from |
| `cdc_stream_arn`, `cdc_stream_name` | pipeline modes |
| `cdc_table_namespace`, `cdc_table_name` | pipeline modes |
| `cdc_dlq_bucket_name`, `cdc_log_group_name` | pipeline modes |
| `cdc_pipeline_security_group_id` | pipeline modes |
| `cdc_pipeline_id` | DMS task ARN or ECS service ARN |

## 2. `modules/cdc-kinesis-delivery` (internal)

Not documented as a public interface. It is called only by the two pipeline submodules.

| Input | Type | Notes |
|---|---|---|
| `name_prefix`, `tags`, `data_tags` | | |
| `kms_key_arn` | string | |
| `table_bucket_arn` | string | |
| `namespace`, `table_name` | string | |
| `create_namespace` | bool | default true. False if the namespace already exists. |
| `delivery_method` | string | `channel` (default, Debezium) or `firehose` (DMS) |
| `schema_definition` | string | channel: Glue JSON Schema document |
| `partition_source_column` | string | channel: the top-level date-time column for `TIME_HOUR` |
| `firehose` | object: `table_metadata_json`, `transform_source_path`, `catalog_access` | firehose: the table to create, the Lambda transform, and Lake Formation or IAM access |
| `data_freshness_seconds` | number | |
| `stream_retention_hours` | number | |
| `subscriber_principal_arns` | list(string) | |
| `producer_role_arns` | list(string) | granted `PutRecord(s)` through the stream resource policy, and also through their identity policy |
| `log_retention_days` | number | |
| `remove_table_on_destroy` | bool | |

| Output | |
|---|---|
| `stream_arn`, `stream_name` | |
| `delivery_method` | |
| `channel_arn`, `channel_name` | channel method |
| `firehose_arn`, `transform_function_name` | firehose method |
| `namespace`, `table_name` | |
| `dlq_bucket_name`, `dlq_bucket_arn` | |
| `schema_arn` | |
| `log_group_name` | delivery log group (`.../<pipeline>/<method>`) |
| `alarm_metric_dimensions` | `{ namespace, dimensions }`: AWS/Kinesis per channel, or AWS/Firehose per delivery stream |

Resources:

- `aws_kinesis_stream`
- `aws_kinesis_resource_policy`
- `aws_glue_registry`, `aws_glue_schema`
- `aws_s3tables_namespace`
- `aws_s3_bucket` (DLQ) with encryption, versioning, lifecycle, public access block and policy
- `aws_iam_role` (channel) and policy
- `aws_cloudwatch_log_group`
- `awscc_kinesis_channel` (channel method)
- firehose method: `aws_lambda_function` (transform, from `archive_file`) with its role and log group,
  `aws_kinesis_firehose_delivery_stream` (Iceberg destination) with its role and log stream,
  `aws_lakeformation_permissions` on the table and namespace
- `terraform_data`, for namespace (and Firehose table) creation and table removal on destroy

## 3. `modules/cdc-dms` (public)

| Input | Type | Default | Notes |
|---|---|---|---|
| common inputs | | | |
| `source` | object: `cluster_identifier`, `writer_endpoint`, `port`, `database_name`, `cluster_security_group_id`, `secret_arn`, `publication_name`, `cluster_arn` | required | For standalone use, `secret_arn` must hold `username` and `password` keys for a user with `rds_replication`. |
| `network` | object: `vpc_id`, `subnet_ids` | required | client subnets (`nonroutable`) with a route to AWS APIs |
| `kms_key_arn` | string | required | |
| `table_bucket_arn` | string | required | |
| `tables` | same shape as root `cdc_config.tables` | `{}` | used for DMS selection rules |
| `delivery` | object: `namespace`, `table_name`, `data_freshness_seconds`, `stream_retention_hours`, `subscriber_principal_arns`, `remove_table_on_destroy`, `catalog_access` | env defaults | DMS delivers through Firehose (2026-12-28) |
| `replication` | object: `instance_class`, `multi_az`, `allocated_storage`, `engine_version`, `initial_snapshot`, `before_image_columns` (`pk-only`/`all`), `create_dms_service_roles` | env defaults | |
| `alarms` | object: `enabled`, `sns_topic_arn`, `latency_threshold_seconds` | env defaults | |
| `cluster_ingress` | bool | `false` | standalone only: adds the 5432 rule on the cluster SG itself |

| Output | |
|---|---|
| `security_group_id` | |
| `replication_instance_arn`, `replication_task_arn` | |
| `slot_name` | |
| delivery outputs | passed through |

Testing:

- plan-only, every environment type
- standalone with `cluster_ingress = true`
- `initial_snapshot = false` sets `migration_type = "cdc"`
- egress 443 to `0.0.0.0/0` (the module creates no VPC endpoints, 2026-12-28)
- delivery through Firehose with the transform, no channel

## 4. `modules/cdc-debezium` (public)

| Input | Type | Default | Notes |
|---|---|---|---|
| common inputs, `source`, `network`, `kms_key_arn`, `table_bucket_arn`, `delivery`, `alarms`, `cluster_ingress` | | | same as `cdc-dms` |
| `engine` | object: `image_tag`, `image_digest`, `cpu`, `memory`, `cpu_architecture` (`ARM64`), `initial_snapshot`, `heartbeat_interval_ms`, `extra_properties` (map(string), passed as additional `DEBEZIUM_SOURCE_*` settings) | module-pinned, env defaults | `extra_properties` keys are validated against `^[a-z0-9.]+$`, and keys that would override the managed settings (credentials, sink, offsets) are rejected |
| `image` | object: `create_pull_through_cache_rule`, `repository_prefix` | `true`, `<name_prefix>-quay` | |
| `redeploy_schedule` | string | `"rate(7 days)"` | |

| Output | |
|---|---|
| `security_group_id` | |
| `ecs_cluster_arn`, `ecs_service_arn`, `task_definition_arn` | |
| `slot_name` | |
| `image_uri` | |
| delivery outputs | passed through |

Testing:

- plan-only, every environment type
- standalone
- `create_pull_through_cache_rule = false` without a prefix fails validation
- the task definition contains no plaintext credential environment variables, only `secrets`
- the service has `deployment_maximum_percent = 100`

## 5. Companion Updates

**`modules/deployer`**: two new policy documents, attached only when the consumer passes
`cdc_modes = ["dms"]` and/or `["debezium"]`:

| Policy | Covers |
|---|---|
| `cdc-common` | `kinesis:*Stream*`, `*Tags*`, `*ResourcePolicy*` on `stream/<prefix>-*`; `cloudformation:*Resource*` (Cloud Control, for awscc); `kinesis:CreateChannel`, `DeleteChannel`, `DescribeChannel`, `UpdateChannel`, `TagResource`; `glue:*Registry*`, `*Schema*` on `registry/<prefix>-*`; `s3tables:CreateNamespace`, `DeleteNamespace`, `GetNamespace`, `GetTable`, `DeleteTable` on the bucket; S3 DLQ bucket management on `<prefix>-*`; `ec2:*VpcEndpoint*`, `*SecurityGroup*`; `iam:*Role*`, `PassRole` on `role/<prefix>-cdc-*` |
| `cdc-dms` | `dms:*` on `<prefix>` resources, `iam:CreateRole` for `dms-vpc-role` / `dms-cloudwatch-logs-role` |
| `cdc-debezium` | `ecs:*Cluster*`, `*Service*`, `RegisterTaskDefinition`, `DeregisterTaskDefinition`; `ecr:*PullThroughCacheRule*`, `*RepositoryCreationTemplate*`; `scheduler:*Schedule*`; `logs:*` on `<prefix>` log groups |

The exact action list is generated with the `generate-deployer-module` skill and the deppolicy MCP
server during implementation.

**`modules/cost-estimation`** new inputs: `cdc_mode`, `cdc_expected_change_gb_per_day` (default 1).
The endpoint line was dropped when the module stopped creating VPC endpoints, and DMS prices Firehose
Iceberg ingest (`firehose_iceberg_ingest_gb`) instead of channel processing (2026-12-28).

| Line item | Pricing filters (service, usage) |
|---|---|
| Writer floor, 0.5 ACU × idle hours | `AmazonRDS`, `Aurora:ServerlessV2Usage` |
| DMS instance and storage | `AWSDatabaseMigrationSvc`, instance type and Multi-AZ |
| Kinesis stream-hour, ingest, retention | `AmazonKinesis`, `OnDemand-StreamHour`, `OnDemand-BilledIncomingBytes`, `OnDemand-ExtendedRetention-ByteHrs` |
| Channel delivery | `AmazonKinesis`, `On-demand-Standard-Channel-ProcessedBytes-S3TablesDestination` |
| Fargate ARM vCPU and GB hours | `AmazonECS`, ARM Fargate usage types |
| Interface endpoints | `AmazonVPC`, `VpcEndpoint-Hours` × endpoints × AZs |
| S3 Tables storage and requests | `AmazonS3`, S3 Tables storage |
| Secret | `AWSSecretsManager` |
