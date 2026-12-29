# Architecture: Change Data Capture (CDC) Support

**Feature**: `002-cdc-streaming` | **Date**: 2026-12-28 | **Plan**: [plan.md](./plan.md) |
**Research**: [research.md](./research.md)

This document gives the design view: topology, data flow, failure behavior and lifecycle. Exact settings
are in `plan.md`, and interfaces are in `modules.md`.

## 1. Component Topology

```mermaid
flowchart LR
  subgraph VPC["Consumer VPC (private database subnets)"]
    AUR[(Aurora PostgreSQL<br/>writer, logical replication on)]
    subgraph DMSMOD["modules/cdc-dms"]
      DMS[DMS replication instance<br/>+ task]
    end
    subgraph DBZMOD["modules/cdc-debezium"]
      ECS[ECS Fargate service<br/>Debezium Server, 1 task]
    end
    VPCE[[The VPC's own endpoints or NAT<br/>(the module creates none)]]
  end
  subgraph DEL["modules/cdc-kinesis-delivery"]
    KDS[(Kinesis Data Stream<br/>on-demand, KMS)]
    GSR[Glue Schema Registry<br/>fixed JSON schema]
    CH[Kinesis channel<br/>debezium]
    LMB[Lambda transform<br/>adds captured_at]
    FH[Data Firehose<br/>dms]
    DLQ[(DLQ S3 bucket)]
  end
  TB[(Consumer S3 table bucket<br/>namespace / cdc_raw)]
  SM[(Secrets Manager<br/>cdc_replicator)]
  ECR[(ECR pull-through cache<br/>quay.io/debezium/server)]
  SUB[Extra subscribers]

  AUR -- pgoutput slot --> DMS
  AUR -- pgoutput slot --> ECS
  DMS -- PutRecords --> KDS
  ECS -- PutRecords --> KDS
  KDS -- debezium --> CH
  GSR -. validates .-> CH
  CH -- Parquet / Iceberg commits --> TB
  CH -- failed rows --> DLQ
  KDS -- dms --> FH
  FH -. invokes .-> LMB
  FH -- Iceberg commits via s3tablescatalog --> TB
  FH -- failed rows --> DLQ
  KDS -. read-only .-> SUB
  DMS -. secret .-> SM
  ECS -. secret at start .-> SM
  ECS -. image pull .-> ECR
  DMS & ECS --- VPCE
```

Only one of `modules/cdc-dms` or `modules/cdc-debezium` exists at a time (FR-004). `external` mode
deploys neither and adds an ingress rule for the consumer's tool.

## 2. Data Flow

1. **Capture**: the producer opens a logical replication connection to the **writer** endpoint, as
   `cdc_replicator` or its `_clone`, on slot `<prefix>_dms` or `<prefix>_debezium`, with publication
   `<prefix>_cdc`.
2. **Initial snapshot** (default): DMS `load` records or Debezium `op = r` records are emitted, then
   streaming starts from the slot's consistent point. Neither tool leaves a gap or duplicates at the
   boundary.
3. **Produce**: each change becomes one JSON record on the shared stream. The partition key is the row's
   primary key (keyless tables use a fixed key).
4. **Validate and write**: for Debezium, the channel buffers for up to `data_freshness_seconds` (300 s),
   validates against the Glue schema, writes Parquet (ZSTD), commits an Iceberg snapshot and partitions
   by `TIME_HOUR` on the top-level capture timestamp. For DMS, whose timestamp is nested in `metadata`,
   Data Firehose buffers for the same window, a Lambda transform adds a top-level `captured_at`, and
   Firehose commits to the table the module created (partitioned by hour of `captured_at`) through the
   S3 Tables catalog integration, granted by Lake Formation by default.
5. **Query**: consumers query `<namespace>.cdc_raw` directly, or through `cdc_changes_v` (README), which
   presents common names and operation codes.

Expected end-to-end latency is the producer's time to publish (seconds), plus the freshness window
(300 s), plus commit. This comes to about 5–6 minutes, within the 10-minute SLO.

## 3. Raw Table Schemas

Both are defined as Glue JSON Schema documents in each submodule's `schemas/` directory. Fields marked
`†` depend on spikes S1 and S2.

**`dms`** (`modules/cdc-dms/schemas/dms-raw-table.json`, an S3 Tables CreateTable metadata document;
Firehose delivery, see §2)

| Column | Source | Iceberg | Required |
|---|---|---|---|
| `captured_at` | `metadata.timestamp`, normalized to UTC by the Lambda transform (partition source, hour) | timestamptz | yes |
| `metadata` | DMS metadata with DMS's own hyphenated keys: `timestamp`, `record-type`, `operation`, `partition-key-type`, `partition-key-value`, `schema-name`, `table-name`, `transaction-id`, `transaction-record-id`, `prev-transaction-id`, `prev-transaction-record-id`, `commit-timestamp`, `stream-position` | struct | yes |
| `data` | row after the change | string (JSON) | no |
| `before_image` | row before an update or delete | string (JSON) | no |

Spike S2 resolved: the channel can partition only on a top-level date-time field, and DMS has none, so
DMS delivers through Data Firehose with a Lambda transform that adds `captured_at`. Row images are JSON
text because DMS rows have no fixed shape.

**`debezium`** (`modules/cdc-debezium/schemas/debezium-raw.json`)

| Column | JSON Schema | Iceberg | Required |
|---|---|---|---|
| `before` | object, `additionalProperties` † | map | no |
| `after` | object, `additionalProperties` † | map | no |
| `source` | object: `version`, `connector`, `name`, `ts_ms`, `snapshot`, `db`, `schema`, `table`, `txid` (Debezium emits `txId`), `lsn`, `xmin` | struct | yes |
| `op` | string, enum `r`, `c`, `u`, `d`, `t`, `m` | string | yes |
| `ts_ms` | string, date-time (converted by `TimestampConverter`), the partition source | timestamptz | yes |
| `transaction` | object (null unless transaction metadata is on) | struct | no |

Camel-case source fields (`txId`) are lowercased by declaring the schema property `txid`. If S3 Tables
rejects them, the unmatched field is dropped silently (spike S1).

## 4. Network Design

| Flow | From | To | Port | Path |
|---|---|---|---|---|
| Replication | pipeline SG | cluster SG | 5432 | in VPC |
| Secrets | DMS instance / ECS agent | Secrets Manager | 443 | the VPC's endpoint, or the public endpoint via NAT |
| Produce | DMS / task | Kinesis | 443 | the VPC's endpoint or NAT. DMS sets `KinesisEndpointOverride` to the regional hostname. |
| Image pull | ECS agent | ECR API/DKR, S3 layers | 443 | the VPC's endpoints or NAT |
| Logs | task (awslogs) | CloudWatch Logs | 443 | the VPC's endpoint or NAT |
| Delivery | Kinesis channel | S3 Tables, Glue, DLQ | n/a | AWS service side |

Pipeline SGs have no ingress rules. Their egress on 443 goes to `0.0.0.0/0`. The module creates no VPC
endpoints (decision of 2026-12-28): the pipeline and the rotation function run in the VPC's subnets tagged
`nonroutable` (or `network_config.client_subnet_ids`) and use the endpoints the VPC already has, through
private DNS, or the public endpoints through NAT. The database subnets need no route out.

## 5. Failure Modes and Recovery

| Failure | Detection | Automatic behavior | Data impact | Operator action |
|---|---|---|---|---|
| Producer stopped (task crash, DMS failure) | ECS `RunningTaskCount < 1`, DMS task state alarm, slot-lag alarm | ECS replaces the task. DMS Multi-AZ fails over (Enhanced). | None while within the WAL cap. Resumes from the stored position. | none |
| Producer stalled past the WAL cap | slot-lag alarm (warning at 50% of the cap), then the slot shows `invalidated` | The slot is invalidated and the cluster stays writable. | Changes between invalidation and restart are lost. | Re-snapshot: recreate the slot by redeploying with `initial_snapshot = true` (runbook). |
| Writer failover | RDS event, plus a reconnect | Producers reconnect to the cluster endpoint within about 5 minutes. Aurora keeps logical slots across failover. | No loss. Possible duplicates, deduplicated by log position. | none |
| Channel delivery failure (schema mismatch) | `DeliveryToIceberg.FailedRowCount > 0`, `DLQDeliverySuccess > 0` | The row goes to the DLQ (identifiers and error only). | Row missing from the raw table. | Triage the DLQ, then replay from the stream within its retention, or re-snapshot the table. |
| Channel stalled | `DeliveryToIceberg.DataFreshness > 900 s` | Kinesis retains the data (24 h / 7 d). | Delayed, not lost, within retention. | Check the channel status and IAM. |
| Credential rotation | Secrets Manager rotation status | The old credential stays valid for one period. The weekly redeploy picks up the new one. | none | none |
| AZ loss | ECS / DMS events | ECS places the task in another AZ. DMS Multi-AZ fails over. Kinesis and the channel are regional. | none | none |

## 6. Lifecycle

| Event | Behavior |
|---|---|
| `none` → `external`/`dms`/`debezium` | The parameter group changes (pending-reboot). Enhanced tiers apply it in the maintenance window, and Baseline applies it immediately with a reboot. The setup SQL creates the publication and grants. The pipeline starts after the reboot. Until then the task retries (DMS task start waits on `rds.logical_replication`). |
| `dms` ↔ `debezium` | The old submodule is destroyed: its destroy-time `terraform_data` drops the old slot, and its channel and stream are removed. The raw table stays. The new submodule creates a new stream and channel. Because a streaming table can't be reused, the new pipeline writes a **new** table. Its name defaults to `cdc_raw_<mode>`, documented as a migration note. |
| Pipeline → `none` | Drop the slot, remove pipeline resources and remove the logical replication parameters (pending reboot). Keep the table unless `remove_tables_on_destroy`. |
| Table list change | Publication `ALTER` through the setup SQL. DMS table mappings update (task modify). Debezium needs no change, because the publication drives what it sees. New tables land in the same raw table (FR-017). |
| Version bump (DMS engine / Debezium tag) | In-place update. ECS rolls the service (with the 0%/100% rule there is a brief gap and no double reader). |

**Table name per mode**: to avoid a channel collision when switching modes, the default `table_name` is
`cdc_raw_dms` or `cdc_raw_debezium`. This changes the plan's `cdc_raw` default and is noted in
`plan.md`.

## 7. Environment Matrix

See `plan.md`, Environment Configuration. The structural difference across tiers is Multi-AZ DMS and
Container Insights for Production and MissionCritical. Everything else is sizing.
