# Research: Change Data Capture (CDC) Support

**Feature**: `002-cdc-streaming` | **Date**: 2026-12-28 | **Plan**: [plan.md](./plan.md)

This file holds all research for the feature: technology decisions, the Well-Architected mapping, curated
modules, best practices and references. `plan.md` holds the decisions and `architecture.md` the design.

## 1. Technology Decisions

### 1.1 Cloud provider, IaC tool and providers

- **Decision**: AWS, Terraform >= 1.11, with these providers:
  - `hashicorp/aws` `>= 6.50, < 7.0` (latest 6.75.0)
  - `hashicorp/awscc` `>= 1.112, < 2.0` (latest 1.112.0)
  - `hashicorp/random` `>= 3.7, < 4.0`
- **Rationale**: unchanged from 001. `awscc` is the only provider with the Kinesis channel resource
  (`awscc_kinesis_channel`, backed by `AWS::Kinesis::Channel`). Every other resource exists in
  `hashicorp/aws`: DMS, Kinesis streams and resource policies, ECS, ECR pull-through cache rules and
  creation templates, EventBridge Scheduler, Glue Schema Registry, S3 Tables namespaces and VPC endpoints.
- **Alternatives considered**:
  - `aws_cloudformation_stack` wrapping `AWS::Kinesis::Channel`. Rejected because drift is hidden inside
    the stack and plan output is opaque.
  - Waiting for `hashicorp/aws` support. Rejected because the timing is unknown.

### 1.2 Delivery path to the raw Iceberg table (FR-014)

- **Decision**: Kinesis Data Streams (on-demand) → Kinesis **channel** → S3 Tables **streaming table**.
  Both modes use it.
- **Rationale**: this is the only fully managed path with no custom code and no extra stage:
  - The channel validates JSON against a Glue Schema Registry schema, writes Parquet (ZSTD) and commits
    Iceberg V2 snapshots.
  - Inline compaction is included.
  - The table is created on first delivery.
- **Constraints to design around**, from the prescriptive guidance:
  - The stream must be on-demand. Provisioned streams are rejected.
  - Records must be JSON that matches the Glue schema. Unknown fields are silently dropped, and records
    missing a required field (including the partition column) go to the DLQ.
  - The DLQ must be an S3 bucket. It receives identifiers and error context, not payloads.
  - Partitioning is `TIME_HOUR` on one `timestamptz` column (a JSON `string` with `format: date-time`),
    and nothing else is offered.
  - The table is service-managed (`managedByService`) and read-only. Schema, partition spec and name
    cannot change after creation. Changing them means deleting the channel and the table.
  - Data freshness is 300–900 s, with a default of 300 s for Kinesis. Only freshness can be updated in
    place.
  - There is no backfill. Only records produced after the channel is `ACTIVE` are delivered.
  - SSE-KMS needs a customer managed key. The stream must not use the AWS managed `aws/kinesis` key.
  - The stream, bucket, registry and DLQ must share an account and region.
  - JSON-to-Iceberg type mapping: `object` with `additionalProperties` becomes `map<string, …>`, an
    `object` with properties becomes a `struct`, and `integer` becomes `int` or `long`.
- **Alternatives considered**:
  - MSK Express + MSK channel: needs at least 3 Express brokers, about $760 a month. Rejected in spec
    Revision 3.
  - Firehose to Iceberg: needs a pre-created table and has the same no-reshape limit without a Lambda.
    It is one component more. Kept as fallback F1, only with a Lambda.
  - Aurora PostgreSQL to S3 Tables integration (preview, December 2026): a managed replica, not raw
    append-only change records. Noted for a future `managed` mode.

### 1.3 `dms` change producer

- **Decision**: a DMS replication instance with one task (`full-load-and-cdc`). Source is Aurora
  PostgreSQL with `pgoutput`. Target is Kinesis with `json-unformatted`.
- **Rationale**:
  - `dms.t3.small` costs about $0.036/h, against $0.082/h for DMS Serverless at 1 DCU, so the instance
    is cheaper at Baseline.
  - It gives one code path for all tiers, with Multi-AZ for Enhanced.
- **Kinesis target behavior** (DMS user guide, "Using Amazon Kinesis Data Streams as a target"):
  - **Format**: `json-unformatted` gives one JSON object per record, matching the channel's
    one-object-per-record requirement.
  - **Metadata**: the reserved fields are record type (`data` or `control`), operation (`load`,
    `insert`, `update`, `delete`), schema name, table name and an ISO 8601 timestamp.
  - **Transaction details**: `IncludeTransactionDetails = true` adds a commit timestamp, a log position,
    `transaction_id`, `previous_transaction_id` and `transaction_record_id`. That covers FR-016's log
    position natively, so the `$AR_H_STREAM_POSITION` transformation from the first plan draft is no
    longer needed.
  - **Large integers**: `UseLargeIntegerValue = true` (DMS 3.5.4+) keeps integers up to 18 digits as
    integers instead of doubles. BigInt values over 16 digits need a `change-data-type` to string.
  - **Before image**: `BeforeImageSettings` has a configurable `FieldName`, so it is set to
    `before_image`, an S3 Tables-safe name. For PostgreSQL, the before image holds only primary key
    columns unless the table has `REPLICA IDENTITY FULL`.
  - **No batch apply**: `BatchApplyEnabled` must stay false for Kinesis targets, or tasks fail and lose
    data.
  - **Partitioning**: the partition key defaults to the primary key. `constant` would give strict global
    order but caps throughput at one shard, so the default stays, and ordering comes from the log
    position (FR-016).
  - **Endpoint hostnames**: from DMS 3.6.1, Kinesis calls use per-account hostnames
    (`<account>.data-kinesis.<region>.amazonaws.com`). With private-only networking, set the
    `KinesisEndpointOverride` extra connection attribute to the classic regional hostname, which the
    `kinesis-streams` interface endpoint's private DNS resolves. This is spike S2b.
  - **Control records**: with `IncludeTableAlterOperations = false` and `IncludeControlDetails = false`,
    they are limited to task events. The Glue schema treats `data`, `before_image` and `metadata` as
    optional, so control records land with nulls instead of going to the DLQ.
- **Alternatives considered**:
  - DMS Serverless: higher Baseline cost and a second sizing model.
  - DMS to S3 Parquet: not Iceberg.

### 1.4 `debezium` change producer

- **Decision**: Debezium Server, latest stable 3.8.0.Final, on ECS Fargate ARM64 with one task and the
  Kinesis sink. The image is pulled through an ECR pull-through cache for `quay.io`.
- **Rationale**:
  - Kafka Connect, and so MSK Connect, writes only to Kafka.
  - Debezium Server's official Kinesis sink writes straight to the shared stream.
  - Fargate gives managed restarts with no hosts.
- **Findings** (debezium.io 3.8 documentation and releases page):
  - **Runtime**: Java 21+.
  - **PostgreSQL support**: 15–19 in 3.8, which covers the module's 15, 16 and 17.
  - **Decoding plugin**: the default is `decoderbufs`, so `debezium.source.plugin.name=pgoutput` must be
    set (Aurora supports `pgoutput`).
  - **Kinesis sink properties**:
    - `debezium.sink.type=kinesis`
    - `debezium.sink.kinesis.region` (required)
    - `debezium.sink.kinesis.endpoint` (optional)
    - `debezium.sink.kinesis.credentials.profile` (optional). Without it the default credential chain
      is used, which includes ECS container credentials, so the task role works.
    - `debezium.sink.kinesis.null.key`, default `default`, used as the partition key for keyless
      tables.
  - **Stream name**: the destination (topic) name, used unchanged. A `ByLogicalTableRouter` transform
    therefore routes every table to one destination named after the shared stream.
  - **Transforms**: `debezium.transforms=<names>`, `debezium.transforms.<name>.type=<class>`, plus the
    transform's own properties. The server supports Kafka Connect SMTs.
  - **Format**: `debezium.format.value=json` is the default. `debezium.format.value.schemas.enable=false`
    removes the schema envelope, which leaves `before`, `after`, `source`, `op`, `ts_ms`.
  - **Offsets, JDBC store**: `io.debezium.storage.jdbc.offset.JdbcOffsetBackingStore`, with properties
    (prefixed `debezium.source.`):
    - `offset.storage.jdbc.connection.url`, `.connection.user`, `.connection.password`
    - `offset.storage.jdbc.table.name`, default `debezium_offset_storage`
    - retry settings

    The pre-3.2 property names differ, so the 3.8 names must be used. The PostgreSQL JDBC driver ships
    with the PostgreSQL connector.
  - **Offsets, file store**: lost when a Fargate task is replaced, so it is not durable without EFS.
  - **Health and logs**: health is at `:8080/q/health`, and console logs are JSON by default
    (`quarkus.log.console.json=true`).
- **Unconfirmed, and folded into spike S3**:
  - the exact quay.io tag and whether a `linux/arm64` image is published. If arm64 is missing, the task
    runs on X86_64, at about 25% more for Fargate.
  - whether the JDBC offset-store module is in the Server distribution. If not, fallback F2 (EFS file
    store).
  - the rule that maps environment variables to dotted property names. If it can't map dynamic keys
    such as `transforms.route.topic.regex`, fallback F3 applies (described in plan.md).
  - whether `TimestampConverter$Value` is on the classpath
  - whether the process exits on a fatal connector error. ECS restarts it only on exit, so a container
    health check on `/q/health` covers the case where it doesn't.

### 1.5 Image supply without NAT

- **Decision**: an `aws_ecr_pull_through_cache_rule` (upstream `quay.io`, prefix `<name_prefix>-quay`)
  plus an `aws_ecr_repository_creation_template` that applies KMS encryption and a lifecycle policy.
  The ECS execution role gets `ecr:BatchImportUpstreamImage` and `ecr:CreateRepository` on the prefix.
  Interface endpoints `ecr.api` and `ecr.dkr`, plus an S3 gateway endpoint, cover the pull.
- **Alternatives considered**:
  - pulling from quay.io directly: needs NAT, about $33 a month or more, and wider egress
  - mirroring the image into ECR from the runner: needs Docker on the runner
  - a consumer-supplied image: still supported, through `image_repository_prefix`

### 1.6 Credential refresh for Debezium

- **Decision**: ECS `secrets` inject the `username` and `password` JSON keys of the `cdc_replicator`
  secret at task start. An EventBridge Scheduler universal target (`aws-sdk:ecs:updateService`,
  `forceNewDeployment = true`) restarts the task weekly.
- **Rationale**: the alternating-users rotator keeps the previous credential valid for one full rotation
  period (30 days by default), so a weekly restart always gets a valid one. Rotating the username along
  with the password is handled, because both keys are injected.
- **Alternatives considered**:
  - an EventBridge rule on `RotationSucceeded`: rule targets can't call `UpdateService` without a Lambda
  - reading the secret in-app: Debezium Server has no Secrets Manager config provider

### 1.7 Scale to zero

- **Finding** (Aurora user guide, "Scaling to Zero ACUs"): with logical replication on, the Aurora
  PostgreSQL writer and readers in promotion tiers 0 and 1 never auto-pause.
- **Decision**: no module logic. The README documents the floor, and the cost estimate prices the writer
  at 0.5 ACU for idle hours.

## 2. Well-Architected Framework Mapping (AWS, 6 pillars)

| Pillar | Applicable best practice | Where applied |
|---|---|---|
| **Operational Excellence** | OPS 04/08: instrument workloads and alert on KPIs | Alarms on `OldestReplicationSlotLag`, `TransactionLogsDiskUsage`, DMS `CDCLatencySource`/`CDCLatencyTarget` and task state, ECS `RunningTaskCount` (Container Insights), `AWS/Kinesis` `DeliveryToIceberg.DataFreshness`, `DeliveryToIceberg.FailedRowCount` and `DeliveryToIceberg.DLQDeliverySuccess` (dimensions `ChannelName`, `StreamName`), and `GetRecords.IteratorAgeMilliseconds` |
| | OPS 05: use IaC with pinned versions | DMS engine, Debezium image tag and digest, and Glue schema versions are pinned in locals |
| | OPS 07: runbooks | README sections: slot invalidated by the WAL cap (re-snapshot), DLQ triage, channel recreation for schema or partition changes, and the Debezium redeploy |
| **Security** | SEC 02/03: least privilege, no long-term credentials | Task, execution, DMS and channel roles scoped to named ARNs. The replicator credential is rotated with alternating users. No access keys. |
| | SEC 08/09: encrypt at rest and in transit | Parent CMK on the stream, channel output, DLQ, ECR cache and logs. DMS uses `verify-full`. Debezium uses `require` with `rds.force_ssl`. All AWS APIs use TLS. |
| | SEC 05: protect networks | Private subnets only. Pipeline SGs have no ingress. Cluster ingress only from the pipeline SG. Interface endpoints are optional. |
| **Reliability** | REL 10/11: fault isolation and automatic recovery | DMS Multi-AZ for Enhanced. ECS replaces failed tasks across AZs. On-demand Kinesis is multi-AZ. The deployment circuit breaker prevents bad rollouts. |
| | REL 09: back up data | The raw table is the durable copy. Stream retention (24 h or 7 d) plus the WAL cap bound recovery without a re-snapshot. |
| | REL 05: avoid unbounded resource use | `max_slot_wal_keep_size` caps WAL kept by a stalled slot. |
| **Performance Efficiency** | PERF 02: select the right compute | ARM64 Fargate. DMS class from the size category. On-demand Kinesis scales on its own. |
| | PERF 03: choose data formats | Iceberg Parquet with ZSTD, hourly partitions and managed compaction. |
| **Cost Optimization** | COST 06/07: right-size and pay for use | Baseline uses the smallest DMS class and a 0.5 vCPU task. On-demand Kinesis. Endpoints are optional. MSK was dropped (about $760 a month saved). |
| | COST 01: cost visibility | Every line item is in `modules/cost-estimation`. |
| **Sustainability** | SUS 05: use efficient hardware | Graviton (ARM64) for Debezium. Serverless components, and no idle brokers. |

## 3. Curated Modules

| Component | Curated module | Used? | Rationale |
|---|---|---|---|
| DMS | `terraform-aws-modules/dms/aws` | No | Principle VII (native resources, small supply chain). The module needs only one instance, two endpoints and one task. |
| ECS service | `terraform-aws-modules/ecs/aws` | No | A single service and task definition. The wrapper would add many unused inputs. |
| Kinesis channel | none | n/a | No curated module exists, and the resource is awscc-only. |
| S3 DLQ bucket | `terraform-aws-modules/s3-bucket/aws` | No | Four native resources (bucket, encryption, public access block, policy), matching 001's style. |

All resources are direct provider resources, as in 001 (Principle VII). No module pins are needed.

## 4. Best Practices and Pitfalls

1. **Replication slots**:
   - Always cap WAL (`max_slot_wal_keep_size`) and alarm below the cap.
   - Drop the slot on destroy.
   - Never leave a slot from a removed pipeline.
   - Turn on heartbeats (`HeartbeatEnable` for DMS, `heartbeat.interval.ms` for Debezium), so quiet
     databases don't hold WAL.
2. **One reader per slot**: the ECS service must never run two tasks (minimum healthy 0%, maximum 100%).
3. **Publications**: create them once, ahead of time, and stop the tools from auto-creating them
   (`publication.autocreate.mode=disabled`). Use `publish_via_partition_root = true` for partitioned
   tables.
4. **Before images**: document `REPLICA IDENTITY FULL` per table for full before images, and its WAL
   cost.
5. **Streaming table immutability**: choose the schema and partition column carefully. Changing them
   means recreating the channel and the table, and the raw history stays in the old table.
6. **DLQ holds no payloads**: replay comes from the stream within its retention, or from re-snapshotting
   the source.
7. **Kinesis duplicates**: both producers are at-least-once. Downstream deduplication uses the log
   position plus source table and key (README view).
8. **Lowercase names**: S3 Tables needs lowercase, underscore-only column names. DMS metadata keys are
   hyphenated (`schema-name`), which is spike S2.

## 5. References

- Aurora auto-pause conditions: https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-serverless-v2-auto-pause.html
- Streaming directly to Iceberg from Kinesis and MSK: https://docs.aws.amazon.com/prescriptive-guidance/latest/apache-iceberg-on-aws/streaming-directly-to-iceberg-from-kinesis-and-msk.html
- Kinesis streaming table delivery, creation and monitoring: https://docs.aws.amazon.com/streams/latest/dev/data-delivery-st-create.html, https://docs.aws.amazon.com/streams/latest/dev/data-delivery-monitoring.html
- `AWS::Kinesis::Channel`: https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-kinesis-channel.html
- `awscc_kinesis_channel`: https://registry.terraform.io/providers/hashicorp/awscc/latest/docs/resources/kinesis_channel
- Kinesis pricing: https://aws.amazon.com/kinesis/data-streams/pricing/
- DMS Kinesis target: https://docs.aws.amazon.com/dms/latest/userguide/CHAP_Target.Kinesis.html
- Firehose Iceberg record requirements: https://docs.aws.amazon.com/prescriptive-guidance/latest/apache-iceberg-on-aws/iceberg-firehose.html
- Debezium Server: https://debezium.io/documentation/reference/stable/operations/debezium-server.html
- Debezium offset storage: https://debezium.io/documentation/reference/stable/configuration/storage.html
- Debezium releases: https://debezium.io/releases/
- ECR pull-through cache: https://docs.aws.amazon.com/AmazonECR/latest/userguide/pull-through-cache-creating-rule.html
