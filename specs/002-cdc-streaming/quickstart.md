# Quickstart: Change Data Capture (CDC) Support

**Feature**: `002-cdc-streaming` | **Date**: 2026-12-28

This guide covers provisioning and validating each CDC mode with the module's examples. It has no IaC
code. `/iac.implement` writes the code, and the examples hold the configuration.

## 1. Prerequisites

| Requirement | Detail |
|---|---|
| Terraform | >= 1.11 |
| Providers | `hashicorp/aws` >= 6.50 < 7.0, `hashicorp/awscc` >= 1.112 < 2.0, `hashicorp/random` >= 3.7 < 4.0. Both AWS providers use the same credentials and region. |
| Runner tools | AWS CLI v2 and a POSIX shell (data API setup, slot drop, table removal, as in 001) |
| AWS permissions | the deployer policies from `modules/deployer` with the CDC modes selected, or an equivalent admin role for first trials |
| Network | private database subnets tagged for NetworkTags in at least 2 AZs. For pipeline modes without the module's endpoints, the subnets need NAT or existing endpoints for Secrets Manager, Kinesis, CloudWatch Logs, ECR and S3. |
| Table bucket | (pipeline modes) an S3 table bucket in the same account and region, **integrated with AWS analytics services** (Glue Data Catalog). The examples create one. |
| Region | Kinesis streaming tables are available (every Kinesis region except `mx-central-1`), plus DMS (for `dms`) or Fargate ARM64 and ECR pull-through cache (for `debezium`) |
| Quota | DMS replication instances (default 20) and ECS services, enough for the example |

**State backend**: the examples use local state. Production stacks use their own backend, and this
module adds no backend requirement.

## 2. Provision

Run each example from its directory (`examples/cdc-external`, `examples/cdc-dms`,
`examples/cdc-debezium`):

1. `terraform init`
2. `terraform plan -out tfplan`. Review that:
   - the cluster parameter group shows `rds.logical_replication = 1` (pending reboot)
   - the plan shows **no** plaintext password anywhere
   - pipeline modes plan the stream, the channel, a namespace and the producer
3. `terraform apply tfplan`

Times to expect, for Development:

| Mode | Time |
|---|---|
| `external` | cluster time, plus about 2 minutes for the reboot and setup SQL |
| `dms` | plus about 15 minutes (DMS instance and task start) |
| `debezium` | plus about 5 minutes (ECS service and first image pull) |

On an existing Enhanced-tier cluster, turning CDC on applies at the **next maintenance window**. Until
then the producer retries. To apply now, reboot the writer during a planned window.

## 3. Validate

Use the data API or psql through the consumer's normal access path. Each check matches a spec Success
Criterion.

1. **Database preparation**
   - `SHOW rds.logical_replication` returns `on`.
   - `SELECT * FROM pg_publication` shows `<prefix>_cdc`, and `pg_publication_tables` lists the
     configured tables.
   - `SELECT slot_name, active FROM pg_replication_slots` shows the mode's slot as active (pipeline
     modes).
2. **Delivery**
   - Insert, update and delete one row in a captured table.
   - Within about 6 minutes, query `<namespace>.<table_name>` in Athena (catalog `s3tablescatalog/<bucket>`).
     Three records should appear with the right operation, row images and log position.
   - Query the README's `cdc_changes_v` view for the same rows under common names.
3. **Metrics**: in CloudWatch, `AWS/Kinesis` `DeliveryToIceberg.SuccessfulRowCount` rises, and
   `FailedRowCount` stays 0.
4. **Idle floor**: with no load for 30 minutes, the writer's `ServerlessDatabaseCapacity` settles at 0.5
   and never 0 (FR-006).
5. **Stall drill**:
   - Stop the producer (DMS: stop the task; debezium: set the service desired count to 0 in the console).
   - Generate writes until the slot-lag alarm fires.
   - Confirm the cluster still accepts writes.
   - Restart the producer and confirm it resumes with no new snapshot (no `load` or `r` records).
6. **Rotation drill**:
   - Rotate the `cdc_replicator` secret on demand.
   - For debezium, force a new deployment of the service.
   - Confirm delivery continues.
7. **Second plan**: `terraform plan` shows no changes.

## 4. Switch Modes or Disable

- **Switching between `dms` and `debezium`**: apply the new `mode`. The old pipeline's slot is dropped,
  and the new pipeline writes to `cdc_raw_<mode>`. The old table stays, so queries that span both use a
  `UNION` of the two views.
- **Disabling** (`mode = "none"`): the slot is dropped, pipeline resources are destroyed and logical
  replication is turned off at the next reboot. The table stays unless `remove_tables_on_destroy = true`.

## 5. Rollback

| Situation | Action |
|---|---|
| Apply failed partway | Fix the cause and re-apply. All setup SQL and slot handling is idempotent. |
| Pipeline is unhealthy after an upgrade (new DMS engine or Debezium tag) | Set the previous version in `cdc_config`, then apply. ECS rolls back automatically through the deployment circuit breaker if the new task never becomes healthy. |
| Records land in the DLQ after a source schema change | Row images are maps, so this should not happen (FR-017). Inspect the DLQ error prefix and open an issue with the error context. |
| Need to remove CDC entirely and quickly | Set `mode = "none"` and apply. If the reboot can't wait for the window, reboot the writer manually. |
| Destroy the example | `terraform destroy`. The examples set `remove_tables_on_destroy = true` and delete their own table bucket. |

## 6. Troubleshooting Pointers

| Symptom | Likely cause | Check |
|---|---|---|
| DMS task fails to start | logical replication is not active yet (no reboot), or no route to Secrets Manager or Kinesis | parameter group status `pending-reboot`; DMS task logs; endpoint SG |
| DMS endpoint test fails on Kinesis with private networking | DMS 3.6.1 per-account Kinesis hostname | `KinesisEndpointOverride` set (module default when endpoints are on) |
| ECS task stuck in `PENDING` | image pull through ECR blocked | `ecr.api` / `ecr.dkr` / S3 gateway endpoints; execution role has `ecr:BatchImportUpstreamImage` |
| Table never appears | the channel creates it on first delivery | produce one change; check the channel status and `DeliveryToIceberg.*` metrics |
| Rows missing, `DLQDeliverySuccess` rising | record does not match the Glue schema (for example, a required field is missing) | DLQ error prefix; schema version |
