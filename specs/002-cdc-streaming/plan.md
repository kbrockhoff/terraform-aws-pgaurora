# Architecture Plan: Change Data Capture (CDC) Support

**Branch**: `002-cdc-streaming` | **Date**: 2026-12-28 | **Spec**: [spec.md](./spec.md)
**Input**: Infrastructure specification from `/specs/002-cdc-streaming/spec.md` (Revision 3)

**Enriched 2026-12-28** by `/iac.enrichplan`. See [research.md](./research.md),
[architecture.md](./architecture.md), [modules.md](./modules.md) and [quickstart.md](./quickstart.md).
The findings are folded in below and marked "(enriched)".

## Summary

This plan adds a `cdc_config` input to the root module with four modes: `none`, `external`, `dms` and
`debezium`.

All modes except `none` prepare the cluster for CDC through the existing parameter group and the existing
data API setup path:

- `rds.logical_replication = 1`
- a WAL cap for replication slots
- a `cdc_replicator` user that is a member of `rds_replication`, rotated with the existing
  alternating-users rotator
- a publication
- slot-lag alarms

Both pipeline modes share one delivery path, built by an internal submodule:

```text
change producer ──► Kinesis Data Streams (on-demand) ──► Kinesis channel ──► S3 Tables streaming table
                    (KMS, retention by tier)             (Glue JSON schema,     (Iceberg V2, ZSTD, TIME_HOUR,
                                                          DLQ bucket)            created on first delivery)
```

| Mode | Change producer | Components the module provisions |
|------|-----------------|----------------------------------|
| `dms` | **DMS replication instance and task** (Aurora PostgreSQL source → Kinesis target) | DMS instance, subnet group, endpoints and task; shared delivery; SG; interface endpoints; IAM; logs and alarms |
| `debezium` | **Debezium Server** (pinned upstream image, Kinesis sink) on **ECS Fargate**, pulled through an **ECR pull-through cache** | ECS cluster, task definition and service; ECR cache rule; weekly redeploy schedule; shared delivery; SG; interface endpoints; IAM; logs and alarms |

There is no custom code, no custom image, no Firehose and no Kafka.

The scale-to-zero decision (FR-006) needs no code. With logical replication on, Aurora holds the writer
(and readers in tiers 0 and 1) at 0.5 ACU. The module leaves `min_capacity = 0` and the auto-pause timer
unchanged.

Estimated standing cost at Baseline, us-east-1, idle to low volume, including the 0.5 ACU writer floor:

| Mode | Endpoints off | Endpoints on |
|------|---------------|--------------|
| `external` | about $46 | n/a |
| `dms` | about $100 | about $130 |
| `debezium` | about $90 | about $165 |

## Technical Context

**Cloud Provider**: AWS, in the regions of 001 where Kinesis Data Streams streaming tables, DMS, ECS
Fargate (ARM64) and ECR pull-through cache for Quay are all available. Streaming tables are offered in
every Kinesis region except `mx-central-1`. The README publishes the region list.

**IaC Tool**: Terraform >= 1.11, unchanged.

**Provider Versions**:
- `hashicorp/aws` `>= 6.50`, with no upper bound (latest is 6.75.0). It covers DMS, Kinesis streams, ECS,
  ECR pull-through cache and creation templates, EventBridge Scheduler, Glue Schema Registry, S3 Tables
  namespaces and VPC endpoints.
- `hashicorp/awscc` `>= 1.112` (new), only for `awscc_kinesis_channel`.
- `hashicorp/random` `>= 3.7`.
- Constraints set minimums only, so consumers can take a new provider major version without waiting for a
  module release (pgaurora-6qzn).

**Module Versions**: no third-party modules (Principle VII).

**Curated Modules**: none used. `terraform-aws-modules/dms` and `terraform-aws-modules/ecs` exist, but
native resources are used, as in 001.

**Pinned application versions** (in locals, with updates as deliberate input changes):
- DMS engine: latest 3.6.x at implementation.
- Debezium Server image: `quay.io/debezium/server`, **3.8.0.Final** (latest stable, Java 21, PostgreSQL
  15–19), pinned by tag and digest. The exact quay tag and arm64 availability are confirmed in spike S3.
  (enriched)

**State Backend**: consumer-owned. This is a library module, and the examples use local state.

**Environment Strategy**: the `environment_type` contract (Baseline vs Enhanced), as in 001.

**Testing**: Terratest plan-only tests (Principle IX), plus applied drills from the spec's Success Criteria,
run per release.

**Security Scanning**: Checkov in CI and TFLint with the AWS ruleset.

**Cost Estimation**: `modules/cost-estimation` with `aws_pricing_product` (Principle X).

**Target Environments**: Ephemeral, Development, Testing, UAT, Production, MissionCritical.

**Compliance**: none mandated. Data classification of the raw table and stream is documented.

### Research findings that shaped the plan

| Finding | Source | Effect |
|---------|--------|--------|
| With logical replication on, the Aurora PostgreSQL writer and tier 0/1 readers never auto-pause | Aurora user guide, "Scaling to Zero ACUs" | FR-006 floor of 0.5 ACU. Documentation and cost estimate only. |
| Kinesis (on-demand only) and MSK (Express only) channels deliver directly to S3 Tables streaming tables. Tables are created on first delivery, service-managed, append-only and `TIME_HOUR`-partitioned on one `timestamptz` column, with 300–900 s freshness. Records are JSON validated against a Glue schema, unknown fields are dropped, and a DLQ S3 bucket is required. | Prescriptive guidance, "Streaming directly to Iceberg from Kinesis and MSK" | The simplest path (FR-014). Fixed per-mode Glue schemas. Kinesis is used for both modes. |
| The MSK path needs at least 3 Express brokers (`m8g.large` at $0.3468/h, about $760 a month) | AWS Pricing API | MSK rejected for cost (spec Revision 3). |
| Kafka Connect, and so MSK Connect, writes only to Kafka. Debezium Server has an official Kinesis sink and ships as `quay.io/debezium/server`. | Debezium docs | Debezium Server on Fargate. |
| ECR pull-through cache supports `quay.io` as an upstream | ECR user guide | No NAT, no image build, no Docker on the runner. |
| Kinesis on-demand prices: $0.04 per stream-hour, $0.08/GB in, $0.035/GB channel delivery to S3 Tables. DMS `dms.t3.small` is about $0.036/h. Fargate ARM is $0.03238 per vCPU-hour and $0.00356 per GB-hour. | AWS Pricing API | Cost table above. |
| `awscc_kinesis_channel` exists (awscc 1.112.0); `hashicorp/aws` has no channel resource | Terraform registry | awscc for one resource. |

## Principles Check

Principles v1.1.0 are configured. Each gate is checked against this plan.

| Principle | Gate | Status | How this plan complies |
|-----------|------|--------|------------------------|
| I. Secure by Default | CMK encryption, TLS, private-only, no default ingress | ✅ | The parent KMS key encrypts the Kinesis stream, the channel output (SSE-KMS, CMK required), DLQ buckets, cached ECR repositories (creation template), log groups and DMS storage. DMS uses `ssl_mode = verify-full`. Debezium uses `sslmode = require`, and `rds.force_ssl` is already enforced. Everything runs in private subnets with dedicated SGs. Cluster CDC ingress comes only from the pipeline SG, or from consumer-listed sources in `external` mode. |
| II. Resilience by Criticality | Tiered HA | ✅ | DMS is Multi-AZ for Production and MissionCritical. The Fargate service runs one task across 2+ AZ subnets, and ECS replaces a failed task in any AZ. Kinesis is regional and multi-AZ. Slot validity bounds recovery (FR-009). |
| III. Cost per Environment, visible before apply | Within budget, itemized | ✅ | `dms` at about $100 is under the $120 target, and `debezium` at about $90 is under $120. Endpoints are itemized separately, as the spec allows. Every line item is in `modules/cost-estimation`. |
| IV. Operability | Metrics, logs and alarms by tier (re-checked after enrichment: channel metrics confirmed) | ✅ | Slot-lag (`OldestReplicationSlotLag`) and `TransactionLogsDiskUsage` alarms. Pipeline alarms: DMS task state and `CDCLatencySource`/`CDCLatencyTarget`; ECS `RunningTaskCount < 1` (Container Insights) for debezium; Kinesis `GetRecords.IteratorAgeMilliseconds`; `AWS/Kinesis` `DeliveryToIceberg.DataFreshness`, `FailedRowCount` and `DLQDeliverySuccess` (dimensions `ChannelName`, `StreamName`). On by default for Production and MissionCritical, opt-in otherwise. |
| V. Compliance without imposing | Opt-in | ✅ | No new compliance-only controls. `data_tags` on every data-holding resource. |
| VI. Small, stable contract | One typed input, no breaking change | ✅ | One new input, `cdc_config`, with `mode = "none"` as the default, so there is no diff for v0.1.0 consumers (a MINOR release). The new top-level input is justified in Complexity Tracking. |
| VII. Explicit dependencies | No shared foundations, native resources, policy documents | ✅ | Subnets come from the parent (NetworkTags). Interface endpoints are pipeline-owned and optional. `awscc` is used for one resource (Complexity Tracking). The ECR cache rule is registry-scoped but uniquely prefixed and optional. |
| VIII. Credentials out of state | Provider-generated and rotated secrets | ✅ | `cdc_replicator` is seeded by an ephemeral `random_password` into `secret_string_wo`, as in 001, and rotated with alternating users. DMS reads the secret through `secrets_manager_arn`. ECS injects `username` and `password` from the secret at task start. Nothing goes into state. |
| IX. Validate before commit | fmt, validate, tflint, docs, Checkov, Terratest | ✅ | New examples and tests for each mode. `examples/complete` gains `cdc_config` in `external` mode. |
| X. Companions in lockstep | Deployer and cost estimation | ✅ | `modules/deployer` gains DMS, Kinesis, Cloud Control (channel), Glue schema registry, S3 Tables, ECS, ECR (pull-through and creation template), Scheduler, VPC endpoint and S3 permissions, scoped by name prefix. `modules/cost-estimation` gains the CDC line items. |

**Post-design re-evaluation (enriched)**: all ten gates still pass. The design adds no new top-level input,
provider or Enhanced-only control beyond what Complexity Tracking already lists. The new runtime facts
(DMS endpoint override, JDBC offset store, per-mode table names) are configuration within the existing
resources.

## Raw Table Layout per Mode (spec FR-016, Revision 2)

The Glue JSON schema is fixed per mode. The service drops unknown fields, and row images are `object`
with `additionalProperties`, which maps to an Iceberg `map<string, …>` (spike S1).

| FR-016 field | `dms` column (DMS Kinesis JSON) | `debezium` column (Debezium JSON, schemas disabled) | Common name in the README view |
|---|---|---|---|
| source schema and table | `metadata.schema_name`, `metadata.table_name` | `source.schema`, `source.table` | `source_schema`, `source_table` |
| operation | `metadata.operation`: `load`, `insert`, `update`, `delete` | `op`: `r`, `c`, `u`, `d` | `op`: `read`, `insert`, `update`, `delete` |
| row after | `data` | `after` | `after` |
| row before / key | `before_image` (`BeforeImageSettings`) | `before` (full image with `REPLICA IDENTITY FULL`, key otherwise) | `before` |
| commit timestamp | `metadata.commit_timestamp` | `source.ts_ms` | `commit_ts` |
| log position | `data._cdc_stream_position` (`$AR_H_STREAM_POSITION` transformation) | `source.lsn` | `log_position` |
| capture timestamp, the `TIME_HOUR` partition | `metadata.timestamp` (ISO 8601) | `ts_ms`, converted to an ISO 8601 string by `TimestampConverter` | `capture_ts` |

The README ships each mode's `CREATE VIEW <namespace>.cdc_changes_v AS ...` for Athena.

## Spikes (first implementation tasks)

- **S1, row-image typing**: register a Glue JSON schema whose row-image fields are `object` with
  `additionalProperties`. Try `{"type":"string"}`, then an untyped `additionalProperties`. Send records
  mixing integer, numeric, boolean, null, text and JSON values. **Pass**: every record lands, with values
  readable. **Fail**: fallback F1.
- **S2, DMS metadata**: confirm that nested `metadata.timestamp` can be the partition source, or add a
  top-level field through a DMS transformation. Confirm the hyphenated key handling (`schema-name`).
- **S3, Debezium Server image** at the pinned tag. Confirm that:
  - the Kinesis sink, the JDBC offset store (`debezium-storage-jdbc`), `ByLogicalTableRouter` and
    `TimestampConverter` ship in the image
  - env-var-only configuration works
  - a forced redeploy resumes from stored offsets with no new snapshot
  - after an alternating-users rotation and redeploy, the task connects as the new user
- **S4, channel metrics: RESOLVED (enriched)**. These are `AWS/Kinesis` `DeliveryToIceberg.*`, with
  dimensions `ChannelName` and `StreamName`. The alarms are:
  - `DataFreshness` above 900 s, for pipeline lag
  - `FailedRowCount` above 0 and `DLQDeliverySuccess` above 0, for pipeline failure
- **S2b, DMS Kinesis hostname (enriched)**: DMS 3.6.1 uses per-account Kinesis hostnames. Confirm that
  the `KinesisEndpointOverride` extra connection attribute, set to the regional hostname, works through
  the `kinesis-streams` interface endpoint.
- S3 also covers (enriched):
  - whether a `linux/arm64` image is published (otherwise use X86_64, about 25% more)
  - the environment-variable-to-property mapping for dynamic keys such as
    `DEBEZIUM_TRANSFORMS_ROUTE_TOPIC_REGEX`
  - whether `TimestampConverter$Value` is on the classpath
  - whether the image has `curl` for a `/q/health` container health check

### Fallbacks

- **F3 (enriched)**: if dynamic keys can't be set through environment variables, the container `command`
  writes one `DEBEZIUM_PROPERTIES` environment variable to `conf/application.properties`, then runs the
  image's `run.sh`. This is a single `sh -c` line of configuration, not application code, and the image
  stays unmodified.

- **F1**: one Firehose stream per pipeline, with a ≤ 50-line Python 3.13 record-transform Lambda that
  stringifies row images into a table the submodule pre-creates. This breaks FR-014's "no custom code" and
  needs the user's approval. It applies only if S1 fails.
- **F2, if S3 shows the image lacks the JDBC offset store**: an EFS access point mounted at
  `/debezium/data`, using `FileOffsetBackingStore`. It adds EFS, mount targets and an SG, about $1 a month.

## Infrastructure Architecture

### Compute Resources

**Aurora (root, changes only)**
- With CDC on, Serverless v2 writer and tier 0/1 readers idle at 0.5 ACU. `min_capacity` and
  `seconds_until_auto_pause` are unchanged (FR-006). Provisioned instances are unaffected.

**`modules/cdc-dms`**

| Setting | Baseline | UAT | Production / MissionCritical |
|---|---|---|---|
| `aws_dms_replication_instance` class | `dms.t3.small` | `dms.c6i.large` (128G/256G: `dms.c6i.xlarge`) | `dms.r6i.large` (128G/256G: `dms.r6i.xlarge`) |
| Multi-AZ | no | no | yes |
| Allocated storage | 50 GiB | 50 GiB | 100 GiB |

- Replication task:
  - `migration_type = "full-load-and-cdc"` (`"cdc"` when `initial_snapshot = false`),
    `start_replication_task = true`
  - Task settings:
    - `BeforeImageSettings`: `EnableBeforeImage = true`, `FieldName = "before_image"`, `ColumnFilter`
      `pk-only` (or `all` when the consumer opts in)
    - CloudWatch logging enabled
    - `BatchApplyEnabled = false` (required for Kinesis targets)
- Table mappings: one `selection` rule per `cdc_config.tables` entry. The log position comes natively from
  `IncludeTransactionDetails`, so the earlier `$AR_H_STREAM_POSITION` transformation is dropped
  (enriched). A `change-data-type` to string is added only for BigInt columns over 16 digits, a
  documented limit.
- Source endpoint: `aurora-postgresql`, Secrets Manager credentials, `ssl_mode = "verify-full"` with an
  `aws_dms_certificate` of the RDS regional bundle. `postgres_settings`:
  - `plugin_name = "pgoutput"`, the publication name, slot name `<prefix>_dms`
  - `heartbeat_enable = true`, `heartbeat_frequency = 5`
- Target endpoint (enriched):
  - `kinesis`, with the shared stream ARN
  - `message_format = "json-unformatted"`
  - `include_transaction_details`, `include_partition_value`, `include_null_and_empty` and
    `use_large_integer_value` set to true
  - `include_control_details` and `include_table_alter_operations` set to false
  - When endpoints are on, `extra_connection_attributes` sets
    `KinesisEndpointOverride=https://kinesis.<region>.amazonaws.com`. DMS 3.6.1+ otherwise uses
    per-account hostnames.

**`modules/cdc-debezium`**

| Setting | Baseline | UAT | Production | MissionCritical |
|---|---|---|---|---|
| Fargate task, ARM64 | 0.5 vCPU / 1 GB | 1 vCPU / 2 GB | 1 vCPU / 2 GB | 2 vCPU / 4 GB |
| Container Insights | off | off | on | on |

- `aws_ecs_cluster`, `aws_ecs_task_definition` (`FARGATE`, `runtimePlatform.cpuArchitecture = ARM64`) and
  `aws_ecs_service`:
  - `desired_count = 1`
  - `deployment_minimum_healthy_percent = 0` and `deployment_maximum_percent = 100`. Only one task ever
    reads the slot.
  - `deployment_circuit_breaker` with rollback
  - `assign_public_ip = false`
  - subnets from the parent
- Image: `<account>.dkr.ecr.<region>.amazonaws.com/<prefix>-quay/debezium/server:<tag>@<digest>`.
  - `aws_ecr_pull_through_cache_rule` with prefix `<prefix>-quay` and upstream `quay.io`, controlled by
    `create_pull_through_cache_rule` (default true). With it set to false, the consumer supplies
    `image_repository_prefix`.
  - `aws_ecr_repository_creation_template` for the prefix (`applied_for = ["PULL_THROUGH_CACHE"]`, KMS
    encryption with the parent key, lifecycle keeps 5 images).
- Container configuration, as environment variables:
  - Sink: `DEBEZIUM_SINK_TYPE=kinesis`, `DEBEZIUM_SINK_KINESIS_REGION`
  - Source:
    - `DEBEZIUM_SOURCE_CONNECTOR_CLASS=io.debezium.connector.postgresql.PostgresConnector`
    - `..._DATABASE_HOSTNAME` (the writer endpoint), `_PORT` and `_DBNAME`
    - `..._DATABASE_SSLMODE=require`
    - `..._PLUGIN_NAME=pgoutput`, `..._PUBLICATION_NAME`, `..._PUBLICATION_AUTOCREATE_MODE=disabled`,
      `..._SLOT_NAME=<prefix>_debezium`
    - `..._SNAPSHOT_MODE=initial` (or `no_data`), `..._HEARTBEAT_INTERVAL_MS=60000`,
      `..._TOPIC_PREFIX=<prefix>`
    - `..._DECIMAL_HANDLING_MODE=string`
  - Offsets:
    - `..._OFFSET_STORAGE=io.debezium.storage.jdbc.offset.JdbcOffsetBackingStore`
    - `..._OFFSET_STORAGE_JDBC_CONNECTION_URL=jdbc:postgresql://<writer>:5432/<db>?sslmode=require`
    - `..._OFFSET_STORAGE_JDBC_CONNECTION_USER`/`_PASSWORD` from secrets, and
      `..._OFFSET_STORAGE_JDBC_TABLE_NAME=debezium_cdc.offsets`. These are the 3.2+ property names; the
      pre-3.2 names are invalid. (enriched)
    - the table is created by the setup SQL and left out of the publication
    - `DEBEZIUM_SINK_KINESIS_NULL_KEY=keyless` (partition key for tables without a primary key)
  - Format: `DEBEZIUM_FORMAT_VALUE=json`, `DEBEZIUM_FORMAT_VALUE_SCHEMAS_ENABLE=false`, and the same for
    the key.
  - Transforms:
    - `DEBEZIUM_TRANSFORMS=route,ts`
    - `route` is `io.debezium.transforms.ByLogicalTableRouter`, with `topic.regex=.*` and replacement set
      to the shared stream name
    - `ts` is `org.apache.kafka.connect.transforms.TimestampConverter$Value`, with `field=ts_ms`,
      `target.type=string` and an ISO 8601 `format`
  - Logging: `QUARKUS_LOG_CONSOLE_JSON=true`.
  - Secrets: ECS `secrets` inject `DEBEZIUM_SOURCE_DATABASE_USER`/`_PASSWORD` and the offset-store
    user/password from the `cdc_replicator` secret's `username` and `password` JSON keys.
- Credential refresh (FR-027): `aws_scheduler_schedule`, `rate(7 days)`, universal target
  `arn:aws:scheduler:::aws-sdk:ecs:updateService` with `{Cluster, Service, ForceNewDeployment: true}`. With
  alternating users, the previous credential stays valid for a full 30-day rotation period, so a weekly
  restart always picks up a current one.

### Data Storage

- **Aurora parameters** (when `mode != none`):

  | Parameter | Value | Notes |
  |---|---|---|
  | `rds.logical_replication` | `1` | pending-reboot |
  | `max_replication_slots` | `10` | |
  | `max_wal_senders` | `10` | |
  | `max_slot_wal_keep_size` | 10 GiB Baseline, 50 GiB UAT, 200 GiB Production and MissionCritical, in MB | FR-009, overridable |
  | `wal_sender_timeout` | `0` | |

- **Setup SQL additions** (idempotent, through the data API):
  - `CREATE PUBLICATION <prefix>_cdc` if missing, then `ALTER PUBLICATION ... SET TABLE ...` or
    `FOR TABLES IN SCHEMA ...`, with `publish_via_partition_root = true`
  - `GRANT rds_replication TO cdc_replicator`
  - debezium only: `CREATE SCHEMA IF NOT EXISTS debezium_cdc AUTHORIZATION cdc_replicator`
- **Replication slots** are created by the tools. A destroy-time `terraform_data` in each pipeline
  submodule drops its slot through the data API (FR-021), with its values captured in `input`.
- **Shared delivery** (`modules/cdc-kinesis-delivery`, internal):
  - `aws_kinesis_stream`: `ON_DEMAND`, KMS with the parent key, retention 24 h (Baseline) or 168 h (UAT
    and above), overridable
  - `aws_s3tables_namespace` in the consumer bucket, defaulting to `name_prefix` with `-` changed to `_`
  - `aws_glue_registry` and `aws_glue_schema` (JSON), holding the mode schema passed in by the caller
  - `awscc_kinesis_channel`:
    - table `cdc_raw_<mode>` (enriched). A mode switch can't reuse a service-managed table, so each mode
      gets its own default name. See architecture.md, Lifecycle.
    - `TIME_HOUR` on the mode's capture-timestamp column
    - `data_freshness_in_seconds = 300` (300–900)
    - ZSTD compression
    - KMS with the parent key
    - CloudWatch logging on
  - DLQ `aws_s3_bucket`: SSE-KMS, versioning, 90-day expiry, public access block and a TLS-only policy
  - Subscriber access (FR-028): `aws_kinesis_resource_policy` granting `kinesis:GetRecords`,
    `GetShardIterator`, `DescribeStream*`, `ListShards` and `SubscribeToShard` to listed principals.
  - Outputs: the stream ARN and name, namespace, table name, DLQ bucket and channel ARN.
- The streaming table is created by the channel on first delivery and is service-managed.
  `remove_tables_on_destroy` calls `aws s3tables delete-table` from a destroy-time `terraform_data`.

### Networking

- Subnets: the parent's database subnets (NetworkTags), passed in by the root, or `subnet_ids` when a
  submodule is used standalone. The debezium service needs 2+ AZs for Enhanced tiers, which is checked at
  plan time.
- Security groups:

  | Group | Ingress | Egress |
  |---|---|---|
  | `<prefix>-cdc-dms` | none | 5432 to the cluster SG, `0.0.0.0/0` on 443 |
  | `<prefix>-cdc-debezium` | none | 5432 to the cluster SG, `0.0.0.0/0` on 443 |
  | Cluster SG | new ingress rule on 5432 from the pipeline SG, or from `cdc_config.external_sources` in `external` mode | |

- No VPC endpoints (changed 2026-12-28, see Implementation Notes): the pipelines and the rotation function
  run in the subnets tagged `nonroutable` and use the VPC's own endpoints or NAT.
- The Kinesis channel is service-side and needs no VPC configuration.

### Security

All documents use `aws_iam_policy_document`, and every resource is named.

**IAM roles**

| Role | Trust | Grants |
|---|---|---|
| `dms-access` | `dms` | `secretsmanager:GetSecretValue` on the replicator secret; `kms:Decrypt` |
| `dms-kinesis-target` | `dms` | `kinesis:PutRecord`, `PutRecords` and `DescribeStream` on the stream; `kms:GenerateDataKey` |
| `dms-vpc-role` and `dms-cloudwatch-logs-role` | `dms` | Account-level. Created only when `create_dms_service_roles = true`, the default. |
| `debezium-task` (task role) | `ecs-tasks` | `kinesis:PutRecord`, `PutRecords`, `DescribeStream`, `DescribeStreamSummary` and `ListShards` on the stream; `kms:GenerateDataKey` |
| `debezium-execution` | `ecs-tasks` | Logs on its log group; `secretsmanager:GetSecretValue` on the replicator secret; `kms:Decrypt`; ECR pull plus `ecr:BatchImportUpstreamImage` and `ecr:CreateRepository` on `repository/<prefix>-quay/*` |
| `debezium-scheduler` | `scheduler` | `ecs:UpdateService` on the service |
| `kinesis-channel` | `kinesis` | Read the stream; `s3tables` table create and write actions on the namespace and its tables; `glue:GetSchemaVersion` on the schema; `s3:PutObject` on the DLQ; logs; KMS |

**Encryption**
- The parent CMK everywhere in the module's scope.
- The parent key policy gains grants for `dms`, `kinesis`, `ecr`, `logs` and `s3`, conditioned on
  `kms:ViaService` and `aws:SourceAccount`.

**TLS**
- DMS uses `verify-full`.
- Debezium uses `require`. The image has no RDS CA bundle, and adding one would need a custom image.
  `rds.force_ssl = 1` still guarantees encryption. This is documented as a known limit.

**Credentials**
- `cdc_replicator` is an internal 001 password user, `read_only` on the captured schemas, with
  `rds_replication` granted.
- It uses the alternating-users rotator. The `_clone` role inherits `rds_replication` and `debezium_cdc`
  access through membership.
- Rotation runs every 30 days by default.

**Checkov skips**, each documented inline:
- `CKV_AWS_18`: S3 access logs for the DLQ, which would add no extra value
- `CKV2_AWS_62`: S3 event notifications for the DLQ, which has no event consumer
- `CKV_AWS_336`: ECS read-only root filesystem, because Debezium Server writes temp files under `/tmp`.
  This will be revisited in spike S3.

### Environment Configuration

These defaults extend the `locals.tf` environment map.

| Concern | Ephemeral / Development / Testing | UAT | Production | MissionCritical |
|---|---|---|---|---|
| WAL cap | 10 GiB | 50 GiB | 200 GiB | 200 GiB |
| DMS class / Multi-AZ | `t3.small` / no | `c6i.large` / no | `r6i.large` / yes | `r6i.large` / yes |
| Debezium task | 0.5 vCPU / 1 GB | 1 vCPU / 2 GB | 1 vCPU / 2 GB | 2 vCPU / 4 GB |
| Stream retention | 24 h | 7 d | 7 d | 7 d |
| CDC alarms | opt-in | opt-in | on | on |
| Channel freshness | 300 s | 300 s | 300 s | 300 s |

`cdc_config` (root, validated) has the following shape:

```hcl
cdc_config = object({
  mode                     = optional(string, "none")   # none | external | dms | debezium
  table_bucket_arn         = optional(string)           # required for dms/debezium, rejected otherwise
  tables = optional(object({
    schemas = optional(list(string), ["public"])
    tables  = optional(list(string), [])               # "schema.table"; empty = whole schemas
    all     = optional(bool, false)
  }), {})
  initial_snapshot         = optional(bool, true)
  wal_keep_size_gb         = optional(number)           # env default
  external_sources         = optional(object({
    security_group_ids = optional(list(string), [])
    cidr_blocks        = optional(list(string), [])
  }), {})
  namespace                = optional(string)
  table_name               = optional(string)             # default "cdc_raw_<mode>" 
  data_freshness_seconds   = optional(number, 300)      # 300..900
  stream_retention_hours   = optional(number)           # env default
  subscriber_principal_arns = optional(list(string), [])
  create_vpc_endpoints     = optional(bool, true)
  remove_tables_on_destroy = optional(bool, false)
  dms = optional(object({
    instance_class           = optional(string)
    multi_az                 = optional(bool)
    create_dms_service_roles = optional(bool, true)
  }), {})
  debezium = optional(object({
    image_tag                      = optional(string)   # module-pinned default
    cpu                            = optional(number)
    memory                         = optional(number)
    create_pull_through_cache_rule = optional(bool, true)
    image_repository_prefix        = optional(string)
    redeploy_schedule              = optional(string, "rate(7 days)")
  }), {})
})
```

### Complexity Level

- **Both tiers apply.** The database preparation is the same across tiers. Pipeline capacity, Multi-AZ,
  Container Insights and alarms follow the tier table.
- No Enhanced-only capability is forced on Baseline types. The 3-AZ broker requirement left with MSK.

### State Management

- Consumer-owned backend, unchanged.
- No secret enters state: the replicator seed is ephemeral and write-only, and DMS and ECS read the secret
  at runtime.
- Service-managed objects outside state: the streaming table (created by the channel), replication slots
  (created by the tools), ECR repositories created by the pull-through cache on first pull, and the
  Debezium offset table (created by the setup SQL, inside the database).
  - Slots are dropped by a destroy-time `terraform_data`.
  - The table is removed by `remove_tables_on_destroy`.
  - Cached ECR repositories are left in place and documented. They are small, and their lifecycle policy
    limits them to 5 images.

## Project Structure

### Documentation (this infrastructure)

```text
specs/002-cdc-streaming/
├── spec.md              # Infrastructure specification - /iac.specify (Revision 3)
├── plan.md              # This file - /iac.plan
├── checklists/
│   └── requirements.md
└── tasks.md             # /iac.tasks
```

### Source Code (repository root)

```text
.
├── versions.tf                  # + hashicorp/awscc >= 1.112
├── variables.tf                 # + cdc_config with validations
├── locals.tf                    # + CDC environment defaults
├── parameter-groups.tf          # + logical replication parameters when mode != none
├── users.tf                     # + internal cdc_replicator password user
├── setup.tf                     # + publication / grants / debezium_cdc schema in setup SQL
├── templates/setup.sql.tftpl
├── network.tf                   # + CDC ingress rules
├── kms.tf                       # + service grants for CDC services
├── alarms.tf                    # + slot lag / transaction log disk alarms
├── cdc.tf                       # new: mode locals, module "cdc_dms" / "cdc_debezium" calls
├── outputs.tf                   # + cdc_* outputs (FR-012)
├── cost-estimation.tf           # + CDC inputs
├── modules/
│   ├── cdc-kinesis-delivery/    # new, internal: stream, Glue registry/schema, channel, namespace, DLQ, resource policy
│   ├── cdc-dms/                 # new: replication instance/subnet group/endpoints/task, SG, endpoints, IAM, alarms, slot drop
│   │   ├── functions/dms_transform.py
│   │   └── schemas/dms-raw-table.json
│   ├── cdc-debezium/            # new: ECS cluster/task/service, ECR cache rule + template, scheduler, SG, endpoints, IAM, alarms, slot drop
│   │   └── schemas/debezium-raw.json
│   ├── deployer/                # + CDC policies
│   └── cost-estimation/         # + CDC line items
├── examples/
│   ├── cdc-external/            # new
│   ├── cdc-dms/                 # new (creates its own table bucket for the example)
│   ├── cdc-debezium/            # new
│   └── complete/                # + cdc_config external
└── test/
    ├── cdc_external_test.go     # new
    ├── cdc_dms_test.go          # new (root + standalone, env types)
    ├── cdc_debezium_test.go     # new (root + standalone, env types)
    └── cdc_validation_test.go   # new (unknown mode, missing/conflicting bucket, freshness range)
```

**Structure Decision**: the existing library-module layout from 001. Each pipeline is a public submodule
that can be used standalone (FR-003). Both call the internal `cdc-kinesis-delivery` submodule, so the
delivery path is written and tested once.

## Implementation Notes (2026-12-28, `/iac.implement`)

What the generated code does differently from the sections above, and why. Sandbox spikes T004–T006 and
drills T067 have not run (they need applies), so items marked *provisional* stay open until they do.

**Spike S3 (Debezium image), done offline from the registry API.** `quay.io/debezium/server:3.8.0.Final`,
index digest `sha256:84565bef40551caa68b4b595085243514b47d02e7ed045156a054bdcceb6f005` (linux/arm64 and
linux/amd64). User `jboss`, entrypoint `/debezium/run.sh`, port 8080, base `ubi8/openjdk-21-runtime`. The
image already contains the Kinesis sink, JDBC offset store, PostgreSQL connector and driver, Kafka Connect
transforms and `curl` for the health check, so fallback F2 (custom image) is not needed. Still unverified
at runtime: the environment-variable mapping of dynamic keys (F3), offset resume after a redeploy,
credential rotation, and pull-through by digest.

**DMS corrections (from the DMS documentation).**
- DMS PostgreSQL sources support only `test_decoding` and `pglogical`, not `pgoutput`. The source endpoint
  uses `test_decoding` (the provider spells it `test-decoding`).
- DMS creates and names its own slot; `SlotName` only works with a pre-created slot plus a start position,
  which `full-load-and-cdc` cannot use. Destroy-time cleanup therefore identifies the slot by its
  connection: just before the task is deleted, the slot held by a session of the replication users is
  recorded in `dms_cdc.owned_slots`, and only recorded slots are dropped (changed after PR #3 review;
  the first version dropped every inactive `test_decoding` slot in the database).
- `CaptureDdls` needs event triggers an `rds_replication` user cannot create, so it is off.
- The heartbeat writes to its own schema, `dms_cdc`, created by the initial SQL and owned by
  `cdc_replicator`. It is excluded from table mappings.
- Both endpoints are encrypted with the module key (`kms_key_arn`), found by Checkov.

**Debezium adjustments.**
- Heartbeat records are dropped before the sink with a `Filter` transform and a `TopicNameMatches`
  predicate, so they never reach the raw table.
- The offsets table lives in `debezium_cdc`, selected with `currentSchema` on the JDBC URL. The schema is
  owned by `cdc_replicator`, and default privileges for both alternating users keep the table usable
  after a rotation switches the username.

**Raw schemas (provisional, spikes S1/S2).** `schemas/dms-raw.json` and `schemas/debezium-raw.json` type the
row images as open objects, and DMS metadata keeps its hyphenated keys, with the partition source
`metadata.timestamp`. How the channel types open objects, and whether it accepts hyphenated nested keys
as a partition source, are what S1 and S2 must confirm; the README views follow the provisional layout.

**Provider requirement.** The module now requires `hashicorp/awscc >= 1.112`. Existing consumers must add
`provider "awscc" {}` even with mode `none`; the README's "Upgrading and providers" section says so. This
is the only change mode `none` consumers see (no resources change).

**Cost estimation.** New `cost_breakdown` keys: `aurora_cdc_writer_floor`, `dms_instance_hours`,
`dms_storage`, `kinesis_stream_hours`, `kinesis_ingest`, `kinesis_extended_retention`,
`kinesis_channel_processed`, `fargate_vcpu_hours`, `fargate_memory_gb_hours`, `vpc_endpoint_hours` and
`s3tables_storage`, with one new assumption, `cost_estimation_config.cdc_change_gb_per_day` (default 1).
Filters were validated in 35 regions. Kinesis channels have no price in mx-central-1, and DMS `c6i`/`r6i`
classes are not sold in 9 regions. Development estimates from live plans: about $160 a month for `dms`
and $208 for `debezium`, where interface endpoints (5 endpoints × 3 subnets) are the largest line.

**Deployer.** New `cdc_modes` and `cdc_table_bucket_arns` inputs and three policies, `cdc-common` (5.6k
characters), `cdc-dms` and `cdc-debezium`. Each mode policy carries its own channel role, to keep
`cdc-common` under the size limit. With one pipeline a role holds 6 policies from this module. Not yet
verified with a live apply as the deployer role.

**Checkov skips beyond Plan §Security.** `CKV_AWS_382` (egress on 443 when the module creates no
endpoints), `CKV_AWS_65` (Container Insights follows the tier), `CKV_AWS_297` (the schedule input holds
no sensitive data), `CKV_AWS_336` (Debezium Server writes temporary files under `/tmp` and `/deployments`), `CKV2_AWS_5` in
`examples/cdc-external` (stand-in security group), and `CKV_AWS_356`/`CKV_AWS_111` in the deployer
(actions without resource-level support, and generated-ID ARNs). Each has its reason inline.

**Tests.** The SQL (T022), validation (T052) and environment-default (T053) cases are in
`tests/cdc.tftest.hcl` rather than spread across the existing files; `tests/cdc_dms.tftest.hcl` and
`tests/cdc_debezium.tftest.hcl` test the submodules standalone. All `tests/` files plan with real
providers (CI assumes the AWS role for them); overrides stand in only for made-up network fixtures,
snapshots, the placeholder account and computed values the assertions read. Terratest plans every example
plus two standalone fixtures, `test/fixtures/cdc-dms-standalone` and `test/fixtures/cdc-debezium-standalone`
(placeholder ARNs, real subnets, planned only), and checks each CDC plan's JSON for credentials planned as
values. `examples/complete` uses mode `external`, so `TestTerraformCdcNone` plans `examples/defaults` only.

**Changes after the PR #3 review (2026-12-28).**
- Producers (DMS task, Debezium service) depend on the whole delivery module, so they start only after the
  channel exists; channels do not backfill.
- `tables.all = true` grants `pg_read_all_data` to both alternating users (revoked otherwise), so the
  snapshot reads every schema. *Provisional*: the master user's right to grant it is confirmed in T067.
- Debezium gets the same selection as the publication through `table.include.list`, so its initial snapshot
  reads only the captured tables.
- The DMS task no longer ignores `replication_task_settings`. *Provisional*: no perpetual diff is confirmed
  in T067.
- The channel log group is named per pipeline (`/aws/cdc/<prefix>/<pipeline>/channel`).
- The CDC idle floor in the cost estimate covers tier-1 readers as well as the writer.
- `cdc_replicator` is reserved only with CDC on; IPv6 external CIDRs and repeated or already-allowed
  external security groups are rejected by validation; 4 vCPU Debezium tasks accept 8–30 GiB.
- The CDC log groups join the key policy only when a pipeline exists, so mode `none` changes nothing.
- The S3 gateway endpoint for Debezium falls back to the VPC's main route table for subnets with no
  association (found by the standalone fixture).

**Fixes outside CDC found by the real-provider tests.** The provisioned Aurora price lookup filtered on
`usagetype`, which AWS abbreviates (`db.r7g.xlarge` is billed as `InstanceUsage:db.r7g.xl`), so every
`xlarge` class failed the plan. It now filters on `instanceType` and `storage`, validated in 35 regions.

**Sandbox apply findings and network change (2026-12-28).** The first sandbox applies of `examples/cdc-dms`
and `examples/cdc-debezium` failed on three problems:
- Security group rule descriptions cannot contain an apostrophe (`pgaurora-dwqa`).
- The channel role lacked `s3tables:TagResource`, `CreateNamespace`,
  `PutTableRecordExpirationConfiguration` and DLQ `s3:ListBucket`, which the AWS data delivery IAM page
  lists. The channel failed with "Unable to access the S3 table bucket" (`pgaurora-hjfg`).
- Interface endpoints with private DNS conflicted with the VPC's own Secrets Manager endpoint and with each
  other (`pgaurora-bmig`).

On that last point the decision is that the module creates no VPC endpoints at all, and no S3 gateway
endpoint. The clients it runs (the rotation function, the DMS replication instance and the Debezium tasks)
are placed in the VPC's subnets tagged `nonroutable`, or in `network_config.client_subnet_ids`. They reach
AWS APIs through the VPC's own endpoints or the public endpoints via NAT, with egress `0.0.0.0/0` on 443.
The rotator's default Secrets Manager egress is now `0.0.0.0/0`, and its `vpc_cidr_block` input was removed.
`cdc_config.create_vpc_endpoints`, the submodules' `network.create_vpc_endpoints` and
`create_s3_gateway_endpoint`, the endpoint cost line and the deployer's VPC endpoint permissions were all
removed. DMS always sets `KinesisEndpointOverride` to the regional hostname, which works both through private
DNS and through NAT.

**Seed password and DMS delivery (2026-12-28).** Two further sandbox findings, decided by the user:
- The multi-user rotation logs in with the AWSCURRENT credentials first, so the seed must be valid on the
  role. `terraform_data.password_seed` sets it as a SCRAM-SHA-256 verifier computed locally
  (`templates/set-seed-password.sh`, python3), through the Data API, so the plaintext never reaches the
  database or a log (`pgaurora-lej8`).
- A Kinesis channel partitions only on a top-level date-time field, and DMS records keep their timestamp in
  `metadata`. DMS now delivers through Data Firehose with a Lambda transform that adds `captured_at`, into
  a table the module creates (`schemas/dms-raw-table.json`, hourly on `captured_at`; row images as JSON
  text). Firehose reaches the table through the `s3tablescatalog` integration; with Lake Formation (the
  default `cdc_config.dms.catalog_access`), the module grants the Firehose role on the table
  (`pgaurora-2ty0`). Debezium keeps the channel. The DMS cost line prices Firehose Iceberg ingest instead
  of channel processing.

**Deferred items (beads).** Kafka-based `debezium` variant (`pgaurora-bn2n`), fallback F2 EFS offset store
(`pgaurora-dvt0`, not needed per S3 offline), Aurora PostgreSQL to S3 Tables managed mode (`pgaurora-x9l7`).

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| New top-level input `cdc_config` | CDC is a new capability with mode-specific settings. Governance requires a reason for any new top-level input. | Extending `cluster_config` would mix pipeline settings into cluster sizing and make the `none` default harder to keep diff-free. |
| New provider `hashicorp/awscc`, for one resource | The Kinesis channel exists only in awscc. | Firehose plus a pre-created table adds a component and the same shaping limits. `aws_cloudformation_stack` hides drift. |
| Runner needs AWS CLI v2 and a POSIX shell for slot drop and table removal | Destroy-time cleanup of service-managed objects outside state. 001's data API setup already requires the same. | No Terraform resource can manage a channel-created table or a tool-created slot. |
| Registry-scoped ECR pull-through cache rule inside a module | Lets Fargate pull the upstream image privately with no image build. | A NAT gateway costs about $33 a month or more and widens egress. Mirroring the image needs Docker on the runner. The rule is uniquely prefixed and can be turned off. |
