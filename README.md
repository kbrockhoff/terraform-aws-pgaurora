# AWS Aurora PostgreSQL Terraform Module

Provisions a production-ready Amazon Aurora PostgreSQL cluster the Brockhoff Cloud way, with
environment-aware defaults, IAM database authentication, RDS-managed master credentials and an initial SQL
setup run through the RDS Data API (no bastion host). It integrates with `terraform-external-context` for
consistent naming and tagging.

## Features

- **Environment-aware defaults**: one `environment_type` sets the compute model, readers, backups, deletion
  protection, log retention, monitoring and alarms. Every value can be overridden.
- **Serverless v2 or provisioned**: Baseline environments run Serverless v2 and scale to zero. Enhanced
  environments run provisioned Graviton instances with readers across Availability Zones.
- **Credentials handled by AWS**: RDS generates, stores (in Secrets Manager, encrypted with the module key)
  and rotates the master password.
- **IAM authentication first**: app and human users log in with IAM auth tokens. Username/password app users
  are supported, with secrets rotated by the AWS-published alternating-users rotation function.
- **Initial SQL setup through the Data API**: schemas, extensions, roles, grants and default privileges,
  run idempotently from Terraform.
- **Extensions**: install `pgvector`, PostGIS, `pg_stat_statements` and others from an allowlist.
- **Snapshot restore**: create the cluster from an Aurora PostgreSQL cluster snapshot.
- **Change data capture**: prepare the cluster for a CDC tool you run (`external`), or stream every change
  to an Iceberg table in your S3 table bucket through AWS DMS (`dms`) or Debezium Server (`debezium`).
- **Security by default**: a customer-managed KMS key for storage, secrets, logs and Performance Insights;
  TLS required (`rds.force_ssl = 1`); no ingress unless you list consumers; optional pgAudit logging.
- **Observability**: postgresql log export, Enhanced Monitoring, Performance Insights, metric alarms and
  availability notifications (failover, failure, maintenance, recovery).
- **GitOps schema migrations**: SQL migration files in your application repository, planned and validated
  on pull requests and applied through each environment's approval gate by a shared GitHub workflow
  ([`modules/schema-migrations`](modules/schema-migrations)).
- **Submodules**: [`modules/proxy`](modules/proxy) (RDS Proxy, IAM auth),
  [`modules/password-rotator`](modules/password-rotator), [`modules/cdc-dms`](modules/cdc-dms),
  [`modules/cdc-debezium`](modules/cdc-debezium), [`modules/schema-migrations`](modules/schema-migrations),
  [`modules/deployer`](modules/deployer) (CI/CD least-privilege policies) and `modules/cost-estimation`.

## Usage

### Basic example

```hcl
module "db" {
  source = "kbrockhoff/pgaurora/aws"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing # us-east-1, for cost estimation
  }

  name_prefix      = "orders-dev"
  environment_type = "Development"
}
```

### Production with users and extensions

```hcl
module "db" {
  source = "kbrockhoff/pgaurora/aws"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = "orders-prd"
  environment_type = "Production"

  cluster_config = {
    size_category = "32G"
    database_name = "orders"
  }

  network_config = {
    allowed_security_group_ids = [aws_security_group.app.id]
  }

  users_config = {
    app_users = {
      orders_api    = {}                                   # IAM, read-write, schema public
      orders_report = { access = "read_only" }
      legacy_batch  = { auth = "password" }                # rotated secret, direct connection only
    }
    human_users = {
      alice = {}                                           # IAM, read-only by default
      bob   = { access = "read_write" }
    }
  }

  extensions = [
    { name = "pgvector" },
    { name = "pg_stat_statements" },
  ]
}
```

Grant each IAM user's role `rds-db:connect` on the ARN in `app_user_connect_arns` or
`human_user_connect_arns`, then connect with a token from `aws rds generate-db-auth-token` over TLS.

See [`examples/`](examples) for the defaults, complete, proxy, standalone password-rotator, snapshot-restore,
CDC and schema-migrations configurations.

## Environment defaults

| Setting | Ephemeral | Development | Testing | UAT | Production | MissionCritical |
|---|---|---|---|---|---|---|
| Compute model | Serverless v2 | Serverless v2 | Serverless v2 | Provisioned | Provisioned | Provisioned |
| Minimum capacity / auto-pause | 0 ACU / 5 min | 0 ACU / 30 min | 0 ACU / 30 min | — | — | — |
| Readers | 0 | 0 | 0 | 1 | 1 | 2 |
| Backup retention (days) | 1 | 7 | 7 | 14 | 30 | 35 |
| Deletion protection | No | No | No | Yes | Yes | Yes |
| Final snapshot on destroy (`keep_final_snapshot`) | No | No | No | No | Yes | Yes |
| Apply changes immediately | Yes | Yes | Yes | No (maintenance window) | No | No |
| Log retention (days) | 7 | 7 | 7 | 30 | 90 | 90 |
| Enhanced Monitoring | Off | Off | Off | Off (opt-in) | 60 s | 15 s |
| Performance Insights | Off | Off | Off | Off (opt-in) | 7 days | 7 days |
| Alarms and availability notifications | Off | Off | Off | Off (opt-in) | On | On |
| KMS key deletion window (days) | 7 | 7 | 14 | 14 | 30 | 30 |
| Secret recovery window (days) | 7 | 7 | 7 | 30 | 30 | 30 |

With `environment_type = "None"`, every value comes from the config objects. Backup retention can be
overridden only through `compliance_config.backup_retention_days`.

## Size categories

`cluster_config.size_category` selects capacity. Override with `instance_class`, `min_capacity` or
`max_capacity`.

| Size | Baseline Serverless v2 (ACU) | Enhanced Serverless v2 override (ACU) | UAT instance | Production / MissionCritical instance |
|---|---|---|---|---|
| `8G` (default) | 0–2 | 0.5–2 | `db.t4g.medium` | `db.r8g.large` |
| `32G` | 0–8 | 2–8 | `db.r8g.large` | `db.r8g.large` |
| `128G` | 0–16 | 4–16 | `db.r8g.xlarge` | `db.r8g.xlarge` |
| `256G` | 0–32 | 8–32 | `db.r8g.2xlarge` | `db.r8g.2xlarge` |

Where `r8g` (or `t4g`) is not offered for the engine version in the region, the previous generation (`r7g`,
`t3`) is used. Storage uses the Standard billing mode. Set `io_optimized = true` for I/O-Optimized.

## Users and authentication

| User type | Login | Default access | Connects through |
|---|---|---|---|
| App user, `auth = "iam"` (default) | IAM auth token | `read_write` | Cluster endpoints or the proxy |
| App user, `auth = "password"` | Rotated Secrets Manager secret | `read_write` | Cluster endpoints only |
| Human user | IAM auth token | `read_only` | Cluster endpoints or the proxy |

Each user gets grants on its `schemas` (default `["public"]`): read-write gives `USAGE, CREATE` on the schema
and all privileges on tables, sequences and functions; read-only gives `USAGE`, `SELECT` and `EXECUTE`.
Default privileges cover objects created later by the master user and every read-write role.

### Password users

The module creates the role `<name>` and its alternate `<name>_clone` (a member of `<name>`), and a secret
`<name_prefix>/users/<name>` encrypted with the module key. The secret is seeded through a write-only
argument, so no password reaches state or plan output, and rotated immediately and then every
`users_config.password_rotation_days` days by the alternating-users function. The secret's `username`
alternates between `<name>` and `<name>_clone`. Passwords are 32 letters and digits, with no punctuation,
because DMS cannot read a secret whose password holds some punctuation characters.

Objects created by either role should be owned by `<name>`. When migrating an application, run DDL after
`SET ROLE <name>;` so ownership does not move with each rotation.

The rotation function runs in the client subnets (see [Network](#network)) and reaches the Secrets Manager
API through the VPC's Secrets Manager endpoint or the public endpoint via NAT. Its egress rule allows HTTPS to
`0.0.0.0/0` by default; list the endpoint's CIDRs in `users_config.secretsmanager_egress_cidr_blocks` to
narrow it. The function is deployed from the AWS Serverless Application Repository, which is available in
the commercial partition only.

## Extensions

`extensions` installs extensions with `CREATE EXTENSION IF NOT EXISTS` during setup. Removing an entry never
drops the extension. Supported: `vector` (alias `pgvector`), `postgis`, `postgis_topology`, `postgis_raster`,
`fuzzystrmatch`, `pg_stat_statements`, `pg_trgm`, `pgcrypto`, `uuid-ossp`, `citext`, `hstore`, `btree_gin`,
`btree_gist`, `tablefunc`, `pgaudit`, `pg_cron` and `pg_partman`.

`pg_stat_statements`, `pgaudit` and `pg_cron` need `shared_preload_libraries`, which the module manages.
`pg_stat_statements` is always preloaded. Adding a preload library to an existing cluster changes a
`pending-reboot` parameter: reboot the instances before setup can create the extension.

## Initial SQL setup (Data API)

When users, extensions or `setup_config.additional_sql_statements` are given, the module enables the Data API
and runs the setup statements with the master secret from the machine running Terraform. The setup runs again
only when the statements change or the cluster is replaced. Requirements on that machine:

- AWS CLI v2 with credentials allowed `rds-data:ExecuteStatement` on the cluster and
  `secretsmanager:GetSecretValue` on the master secret (the [deployer](modules/deployer) policies include both)
- a POSIX shell (`sh`). On Windows, use WSL or Git Bash.

No network path to the database is needed. Additional statements are visible in plan output, so they must
never contain credentials, and they must be safe to run more than once. Keep the setup to roles, grants and
extensions: put tables, indexes and other application schema in [migrations](#schema-migrations).

## Schema migrations

[`modules/schema-migrations`](modules/schema-migrations) adds versioned SQL migrations (Flyway) run from
GitHub Actions: the shared workflow
[`.github/workflows/schema-migrations.yml`](.github/workflows/schema-migrations.yml) runs `plan` and a
rolled-back `validate` on pull requests, then `apply` in each environment after a merge, as a short ECS
Fargate task inside the VPC that connects with IAM authentication. Every run is recorded in the database
and the artifact bucket, and Production gets a failure alarm and an optional drift check.

The root module is unchanged. Declare the migration role as an IAM read-write app user whose schemas
include the history schema, and pass the cluster outputs to the submodule:

```hcl
users_config = {
  app_users = {
    schema_migrator = { access = "read_write", schemas = ["schema_migrations", "app"] }
  }
}
```

See [`examples/schema-migrations`](examples/schema-migrations), including the caller workflow for your
application repository.

## Snapshot restore

Set `cluster_config.snapshot_identifier` to a cluster snapshot ID or ARN. The restored cluster keeps the
snapshot's databases and master username, is encrypted with the module key, and has RDS manage the master
password from then on. Set `database_name` to the restored database setup should run in (default `postgres`).
`engine_version` must have the same major version as the snapshot. Changing `snapshot_identifier` later is
ignored; use `terraform apply -replace` to rebuild from a different snapshot.

When the snapshot is created in the same configuration, its ARN is unknown at plan time and the module
cannot tell whether a restore is requested. Pass it in a string template, which Terraform knows is never
null, and the module reads the snapshot during apply:

```hcl
snapshot_identifier = "arn:${trimprefix(aws_db_cluster_snapshot.seed.db_cluster_snapshot_arn, "arn:")}"
```

See [`examples/snapshot-restore`](examples/snapshot-restore).

### Restoring snapshots from older major versions

Only PostgreSQL 15, 16 and 17 snapshots are accepted. To restore an older snapshot, restore it outside this
module, upgrade the major version in place (`aws rds modify-db-cluster --engine-version ...
--allow-major-version-upgrade`), take a new snapshot, and pass that snapshot to the module.

## RDS Proxy

[`modules/proxy`](modules/proxy) puts an RDS Proxy in front of the cluster, with IAM authentication from
client to proxy and from proxy to database, TLS required, and an optional read-only endpoint. Password users
cannot use the proxy; they connect directly to the cluster endpoints.

```hcl
module "proxy" {
  source = "kbrockhoff/pgaurora/aws//modules/proxy"

  name_prefix               = "orders-prd"
  cluster_id                = module.db.cluster_id
  cluster_resource_id       = module.db.cluster_resource_id
  cluster_security_group_id = module.db.security_group_id
  kms_key_arn               = module.db.kms_key_arn
  iam_user_names            = ["orders_api", "orders_report"]
  reader_endpoint_enabled   = true
}
```

Clients that connect through the proxy need `rds-db:connect` on the proxy-scoped ARNs in the proxy module's
`client_connect_arns` output; `app_user_connect_arns` authorizes direct cluster connections only.

## Change data capture

`cdc_config.mode` selects one of four modes:

| Mode | What the module adds |
|---|---|
| `none` (default) | Nothing. Upgrading from v0.1 changes no resources. |
| `external` | Logical replication, a rotated `cdc_replicator` user with `rds_replication`, a publication, and PostgreSQL ingress for `external_sources` only. You run the CDC tool. |
| `dms` | `external`'s database setup plus [`modules/cdc-dms`](modules/cdc-dms): an AWS DMS instance and task writing to a Kinesis stream, delivered by a Kinesis channel into `<namespace>.cdc_raw_dms` in your table bucket. |
| `debezium` | `external`'s database setup plus [`modules/cdc-debezium`](modules/cdc-debezium): one Debezium Server task on ECS Fargate writing to a Kinesis stream, delivered into `<namespace>.cdc_raw_debezium`. |

```hcl
cdc_config = {
  mode                  = "debezium"
  table_bucket_arn      = aws_s3tables_table_bucket.lake.arn # same account and region as the cluster
  table_writer_role_arn = var.lake_writer_role_arn           # created by your data lake process
  tables                = { schemas = ["public", "sales"], tables = ["audit.events"] } # or { all = true }
}
```

The module does not configure Lake Formation. The role that writes the raw table
(`table_writer_role_arn`) comes from outside, together with any Lake Formation grants on the table. Its
trust policy must allow `firehose.amazonaws.com` for `dms` or `kinesis.amazonaws.com` for `debezium`. The
module attaches one inline policy, `<name_prefix>-cdc-<mode>-delivery`, with the access delivery needs:
stream read, table write, the dead-letter bucket, logs and the KMS key. Where Lake Formation governs the
account's S3 Tables analytics integration, grant the role `ALL` on the raw table (Lake Formation vends
write credentials only to such a principal) and `DESCRIBE` on its namespace.

For `dms`, the module creates the namespace and the raw table during apply, so on a first deployment the
grants can only be made after that apply. Make them before Firehose's one-hour retry window ends; records
that reach the dead-letter bucket meanwhile must be replayed onto the stream. Alternatively, create the
namespace and table beforehand from `modules/cdc-dms/schemas/dms-raw-table.json` with the module's KMS key,
grant the role, then apply: the module keeps a table that already exists. For `debezium`, the channel
creates the table on its first delivery, so before applying grant the role `DESCRIBE` and
`CREATE_TABLE` on the namespace and `ALL` on all of its tables (the wildcard table grant).

What applies in every mode but `none`:

- **Scale to zero becomes a 0.5 ACU floor.** Aurora does not pause a Serverless v2 writer while logical
  replication is on, so the writer idles at its minimum (0.5 ACU) instead. The cost
  estimate prices this as `aurora_cdc_writer_floor`.
- **Turning CDC on or off reboots the writer.** `rds.logical_replication` is a static parameter. The module
  sets it with `apply_method = "pending-reboot"`; plan a reboot in a maintenance window, or the change
  takes effect at the next one. Consumers cannot override it through `cluster_parameters`.
- **A WAL cap protects the cluster.** `max_slot_wal_keep_size` (`wal_keep_size_gb`, 10 GiB for
  Development, 200 GiB for Production) stops an abandoned slot from filling storage. A slot that falls
  further behind is invalidated and the pipeline must be resynchronized. Production tiers alarm on slot
  lag at half the cap and on transaction log usage.
- **Credentials rotate.** The `cdc_replicator` secret uses the alternating-users rotation of other
  password users, so its username switches between `cdc_replicator` and `cdc_replicator_clone`. Read
  both fields from the secret on every connection.
- **The publication is `<name_prefix with _>_cdc`.** Listed schemas use `TABLES IN SCHEMA`, so new tables
  in them are captured without a change. Partitioned tables publish through the root
  (`publish_via_partition_root`).

### Raw tables

Each pipeline writes one append-only Iceberg table (ZSTD Parquet, partitioned by hour of capture time),
committed every `data_freshness_seconds`. Records that fail delivery land in the dead-letter bucket
(`cdc_dlq_bucket_name`), and an alarm fires on them. Row images are stored as maps or JSON text, so
column changes on source tables never break the pipeline.

- **debezium**: a Kinesis channel writes an S3 Tables streaming table that it creates on the first
  delivery, about 5 minutes after the first change, so the table is not visible right after apply.
- **dms**: DMS records keep their timestamp inside `metadata`, which a channel cannot partition on, so
  Data Firehose delivers them through a small Lambda transform (`<name_prefix>-cdc-dms-transform`) that
  adds a top-level `captured_at`. The module creates the table at apply; Firehose writes it as
  `table_writer_role_arn`.

| Field | `cdc_raw_dms` column | `cdc_raw_debezium` column |
|---|---|---|
| Source schema / table | `metadata."schema-name"`, `metadata."table-name"` | `source.schema`, `source.table` |
| Operation | `metadata.operation`: `load`, `insert`, `update`, `delete` | `op`: `r`, `c`, `u`, `d` |
| Row after | `data` (JSON text) | `after` (null for deletes) |
| Row before | `before_image` (JSON text, updates and deletes) | `before` (with `REPLICA IDENTITY FULL`, else key only) |
| Commit time | `metadata."commit-timestamp"` | `source.ts_ms` (epoch ms) |
| Log position | `metadata."stream-position"`, `metadata."transaction-record-id"` | `source.lsn`, `source.txId` |
| Capture time (partition) | `captured_at` (timestamptz, from `metadata.timestamp`) | `ts_ms` (ISO-8601) |

The views below project either table onto the same names and Debezium-style operation codes, so
downstream jobs can be written once. Create the one for your mode in Athena, in the S3 Tables catalog:

```sql
-- dms
CREATE OR REPLACE VIEW cdc_changes_v AS
SELECT metadata."schema-name"                                   AS source_schema,
       metadata."table-name"                                    AS source_table,
       CASE metadata.operation WHEN 'load' THEN 'r' WHEN 'insert' THEN 'c'
                               WHEN 'update' THEN 'u' WHEN 'delete' THEN 'd' END AS op,
       json_parse(data)                                         AS row_after,
       json_parse(before_image)                                 AS row_before,
       from_iso8601_timestamp(metadata."commit-timestamp")      AS committed_at,
       metadata."stream-position"                               AS log_position,
       captured_at
FROM cdc_raw_dms
WHERE metadata."record-type" = 'data';

-- debezium
CREATE OR REPLACE VIEW cdc_changes_v AS
SELECT source.schema                                    AS source_schema,
       source.table                                     AS source_table,
       op,
       after                                            AS row_after,
       before                                           AS row_before,
       from_unixtime(source.ts_ms / 1000e0)             AS committed_at,
       CAST(source.lsn AS varchar)                      AS log_position,
       from_iso8601_timestamp(ts_ms)                    AS captured_at
FROM cdc_raw_debezium;
```

`log_position` orders changes within one pipeline only; DMS and Debezium positions are not comparable.

### Upgrading and providers

The pipeline modes manage the Kinesis channel with the `hashicorp/awscc` provider, and package the
DMS record transform with `hashicorp/archive`, so the module now requires both (`awscc >= 1.112`,
`archive >= 2.4`; `archive` needs no provider block). Configure it next to `aws`, in the same region, as every example does:

```hcl
provider "awscc" {}
```

Mode `none` creates no `awscc` resources, but Terraform still asks for the provider at `init`.

## Bringing your own KMS key

With `encryption_config = { create_kms_key = false, kms_key_id = "<key ARN>", kms_key_deletion_window_days = 14 }`
(all three attributes are required), the key policy must allow:

- RDS, through `kms:ViaService = rds.<region>.amazonaws.com`: `CreateGrant`, `Decrypt`, `DescribeKey`,
  `Encrypt`, `GenerateDataKey*`, `ReEncrypt*`, and `RetireGrant`/`RevokeGrant` with
  `kms:GrantIsForAWSResource`
- Secrets Manager, through `kms:ViaService = secretsmanager.<region>.amazonaws.com`, for the master and
  password-user secrets
- the `logs.<region>.amazonaws.com` service principal, scoped by `kms:EncryptionContext:aws:logs:arn` to the
  `/aws/rds/cluster/<name_prefix>/*`, `/aws/rds/proxy/<name_prefix>-proxy` and
  `/aws/lambda/<name_prefix>-pwrotator` log groups
- `sns.amazonaws.com`, `cloudwatch.amazonaws.com` and `events.rds.amazonaws.com`: `Decrypt` and
  `GenerateDataKey*`, for the encrypted alarm topic
- with a CDC pipeline: use through `kinesis`, `dms`, `ecr`, `s3` and `s3tables` (`kms:ViaService`) by the
  account's principals, the `maintenance.s3tables.amazonaws.com` principal for table compaction, the
  `/aws/cdc/<name_prefix>/*` log groups, and `dms.amazonaws.com` or `events.amazonaws.com` publishing to
  the alarm topic

The module's own key policy (`kms.tf`) is a working reference.

## Network

Every module and submodule finds its network by the `<networktags_name>` tag (default key `NetworkTags`)
unless it is given one:

| What | Tag value | Override (root module) | Override (submodules) |
|---|---|---|---|
| VPC | `standard` | `network_config.vpc_id` | `vpc_id` or `network.vpc_id` |
| Cluster and proxy subnets | `database` | `network_config.subnet_ids` | `subnet_ids` (proxy) |
| Lambda, ECS and DMS subnets | `nonroutable` | `network_config.client_subnet_ids` | `subnet_ids` or `network.subnet_ids` |

Subnets are looked up inside the VPC. Explicit subnets without an explicit VPC set the VPC to theirs.

The cluster is placed in the database subnets. The subnets must span at least 2 Availability Zones, or
3 when there are 2 or more readers. The cluster security group has no ingress rules except those for
`network_config.allowed_security_group_ids` and `allowed_cidr_blocks`, the proxy, the rotation function,
`cdc_config.external_sources` (mode `external`) and the CDC pipeline's security group (modes `dms` and
`debezium`).

The database clients the module runs (the password rotation function, the DMS replication instance and the
Debezium tasks) are placed in the VPC's subnets tagged `<networktags_name> = "nonroutable"`, or in
`network_config.client_subnet_ids`. The database subnets need no route out. The module creates no VPC
endpoints: the clients reach AWS APIs through the endpoints the VPC already has (their private DNS) or the
public endpoints through NAT, with HTTPS egress open on 443. Traffic through NAT, such as change records
sent to Kinesis, is billed by the NAT gateway and is not in the cost estimate.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_archive"></a> [archive](#requirement\_archive) | >= 2.4 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |
| <a name="requirement_awscc"></a> [awscc](#requirement\_awscc) | >= 1.112 |
| <a name="requirement_random"></a> [random](#requirement\_random) | >= 3.7 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_cdc_debezium"></a> [cdc\_debezium](#module\_cdc\_debezium) | ./modules/cdc-debezium | n/a |
| <a name="module_cdc_dms"></a> [cdc\_dms](#module\_cdc\_dms) | ./modules/cdc-dms | n/a |
| <a name="module_password_rotator"></a> [password\_rotator](#module\_password\_rotator) | ./modules/password-rotator | n/a |
| <a name="module_pricing"></a> [pricing](#module\_pricing) | ./modules/cost-estimation | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_log_group.postgresql](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_metric_alarm.acu](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.cdc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.connections](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.cpu](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.local_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.memory](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.replica_lag](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_db_event_subscription.cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_event_subscription) | resource |
| [aws_db_event_subscription.instances](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_event_subscription) | resource |
| [aws_db_parameter_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_parameter_group) | resource |
| [aws_db_subnet_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_subnet_group) | resource |
| [aws_iam_role.monitoring](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy_attachment.monitoring](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_kms_alias.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_rds_cluster.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/rds_cluster) | resource |
| [aws_rds_cluster_instance.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/rds_cluster_instance) | resource |
| [aws_rds_cluster_parameter_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/rds_cluster_parameter_group) | resource |
| [aws_secretsmanager_secret.password_user](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret_rotation.master](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_rotation) | resource |
| [aws_secretsmanager_secret_rotation.password_user](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_rotation) | resource |
| [aws_secretsmanager_secret_version.password_user_seed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [aws_security_group.cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_sns_topic.alarms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic) | resource |
| [aws_sns_topic_policy.alarms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic_policy) | resource |
| [aws_vpc_security_group_ingress_rule.cdc_from_cidr_blocks](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.cdc_from_pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.cdc_from_security_groups](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_cidr_blocks](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_password_rotator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_security_groups](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [terraform_data.password_seed](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.setup](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names. Designed to be generated by terraform-external-context module. Used as the cluster identifier. | `string` | n/a | yes |
| <a name="input_alarms_config"></a> [alarms\_config](#input\_alarms\_config) | Metric alarms and availability notifications. enabled = null takes the environment default (on for Production and MissionCritical). Thresholds are optional overrides. | <pre>object({<br/>    enabled                  = optional(bool)<br/>    create_sns_topic         = optional(bool, true)<br/>    sns_topic_arn            = optional(string, "")<br/>    cpu_percent              = optional(number, 80)<br/>    acu_percent              = optional(number, 90)<br/>    freeable_memory_bytes    = optional(number, 268435456)<br/>    free_local_storage_bytes = optional(number, 2147483648)<br/>    replica_lag_ms           = optional(number, 2000)<br/>    connections_band_width   = optional(number, 2)<br/>  })</pre> | `{}` | no |
| <a name="input_cdc_config"></a> [cdc\_config](#input\_cdc\_config) | Change data capture. mode selects what the module provisions:<br/>- "none" (default): nothing changes.<br/>- "external": the cluster is prepared for logical replication (parameters, a cdc\_replicator user with<br/>  rds\_replication, a publication, slot alarms) for a CDC tool you run yourself.<br/>- "dms": "external" plus the cdc-dms submodule (DMS replication instance and task, Kinesis stream and<br/>  channel) writing raw change records to an Iceberg streaming table in table\_bucket\_arn.<br/>- "debezium": "external" plus the cdc-debezium submodule (Debezium Server on ECS Fargate, Kinesis<br/>  stream and channel) writing to an Iceberg streaming table in table\_bucket\_arn.<br/>With logical replication on, Aurora keeps Serverless v2 writers at 0.5 ACU instead of pausing.<br/>Attributes:<br/>- table\_bucket\_arn: S3 table bucket for the raw table. Required for dms and debezium, rejected otherwise.<br/>- table\_writer\_role\_arn: IAM role that writes the raw table, created outside the module with any Lake<br/>  Formation grants on the table (Lake Formation is not configured by this module). Its trust policy must<br/>  allow firehose.amazonaws.com (dms) or kinesis.amazonaws.com (debezium). The module attaches an inline<br/>  policy named <name\_prefix>-cdc-<mode>-delivery with the delivery access. Required for dms and debezium,<br/>  rejected otherwise.<br/>- tables: what to capture. schemas (default ["public"]) and tables ("schema.table"), or all = true.<br/>- initial\_snapshot: emit the existing rows before streaming changes.<br/>- wal\_keep\_size\_gb: WAL kept for a lagging slot before it is invalidated. Null uses the environment<br/>  default (10 GiB Baseline, 50 GiB UAT, 200 GiB Production and MissionCritical).<br/>- external\_sources: security groups and CIDR blocks admitted on the database port (external only).<br/>- namespace, table\_name: where the raw table is written. Defaults: name\_prefix with - changed to \_,<br/>  and cdc\_raw\_<mode>.<br/>- data\_freshness\_seconds: delivery buffering window, 300 to 900.<br/>- stream\_retention\_hours: Kinesis retention. Null uses the environment default (24 h Baseline, 7 days otherwise).<br/>- subscriber\_principal\_arns: IAM principals allowed to read the stream.<br/>- remove\_tables\_on\_destroy: delete the raw table when the pipeline is destroyed.<br/>CDC alarms follow alarms\_config.enabled and go to the module's alarm topic.<br/>- dms: instance\_class, multi\_az, create\_dms\_service\_roles (the account-level dms-vpc-role and<br/>  dms-cloudwatch-logs-role; set false when they already exist).<br/>- debezium: image\_tag, cpu, memory, create\_pull\_through\_cache\_rule, image\_repository\_prefix,<br/>  redeploy\_schedule. | <pre>object({<br/>    mode                  = optional(string, "none")<br/>    table_bucket_arn      = optional(string)<br/>    table_writer_role_arn = optional(string)<br/>    tables = optional(object({<br/>      schemas = optional(list(string), ["public"])<br/>      tables  = optional(list(string), [])<br/>      all     = optional(bool, false)<br/>    }), {})<br/>    initial_snapshot = optional(bool, true)<br/>    wal_keep_size_gb = optional(number)<br/>    external_sources = optional(object({<br/>      security_group_ids = optional(list(string), [])<br/>      cidr_blocks        = optional(list(string), [])<br/>    }), {})<br/>    namespace                 = optional(string)<br/>    table_name                = optional(string)<br/>    data_freshness_seconds    = optional(number, 300)<br/>    stream_retention_hours    = optional(number)<br/>    subscriber_principal_arns = optional(list(string), [])<br/>    remove_tables_on_destroy  = optional(bool, false)<br/>    dms = optional(object({<br/>      instance_class           = optional(string)<br/>      multi_az                 = optional(bool)<br/>      create_dms_service_roles = optional(bool, true)<br/>    }), {})<br/>    debezium = optional(object({<br/>      image_tag                      = optional(string)<br/>      image_digest                   = optional(string)<br/>      cpu                            = optional(number)<br/>      memory                         = optional(number)<br/>      create_pull_through_cache_rule = optional(bool, true)<br/>      image_repository_prefix        = optional(string)<br/>      redeploy_schedule              = optional(string, "rate(7 days)")<br/>    }), {})<br/>  })</pre> | `{}` | no |
| <a name="input_cluster_config"></a> [cluster\_config](#input\_cluster\_config) | Cluster settings. Attributes left null take the environment\_type default.<br/>- engine\_version: PostgreSQL major ("15", "16", "17") or full version ("16.6"). Default "17".<br/>- size\_category: 8G, 32G, 128G or 256G. Selects serverless capacity and provisioned instance class.<br/>- compute\_model: "serverless" or "provisioned".<br/>- instance\_class, min\_capacity, max\_capacity: explicit overrides of the size category mapping.<br/>- reader\_count: number of readers (0-15).<br/>- io\_optimized: use the I/O-Optimized storage billing mode instead of Standard.<br/>- database\_name: initial database to create. Ignored when restoring from a snapshot.<br/>- snapshot\_identifier: ID or ARN of a cluster snapshot to create the cluster from.<br/>- master\_password\_rotation\_days: schedule for the RDS-managed master secret. Null keeps the RDS default.<br/>- cluster\_parameters, instance\_parameters: extra parameter group settings. rds.force\_ssl cannot be overridden. | <pre>object({<br/>    engine_version                = optional(string, "17")<br/>    size_category                 = optional(string, "8G")<br/>    compute_model                 = optional(string)<br/>    instance_class                = optional(string)<br/>    min_capacity                  = optional(number)<br/>    max_capacity                  = optional(number)<br/>    reader_count                  = optional(number)<br/>    io_optimized                  = optional(bool, false)<br/>    database_name                 = optional(string)<br/>    snapshot_identifier           = optional(string)<br/>    deletion_protection           = optional(bool)<br/>    apply_immediately             = optional(bool)<br/>    preferred_backup_window       = optional(string, "07:00-08:00")<br/>    preferred_maintenance_window  = optional(string, "sun:08:30-sun:09:30")<br/>    allow_major_version_upgrade   = optional(bool, false)<br/>    master_password_rotation_days = optional(number)<br/>    cluster_parameters = optional(list(object({<br/>      name         = string<br/>      value        = string<br/>      apply_method = optional(string, "pending-reboot")<br/>    })), [])<br/>    instance_parameters = optional(list(object({<br/>      name         = string<br/>      value        = string<br/>      apply_method = optional(string, "pending-reboot")<br/>    })), [])<br/>  })</pre> | `{}` | no |
| <a name="input_compliance_config"></a> [compliance\_config](#input\_compliance\_config) | Opt-in compliance controls.<br/>- audit\_logging\_enabled: enable pgAudit session logging of DDL and role changes (pgaudit.log = ddl,role), exported to CloudWatch Logs. Object auditing uses the rds\_pgaudit role.<br/>- log\_retention\_days: override the environment default log retention.<br/>- backup\_retention\_days: override the environment default backup retention (the only backup retention override). | <pre>object({<br/>    audit_logging_enabled = optional(bool, false)<br/>    log_retention_days    = optional(number)<br/>    backup_retention_days = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_cost_estimation_config"></a> [cost\_estimation\_config](#input\_cost\_estimation\_config) | Configuration object for monthly cost estimation. Usage the configuration does not determine<br/>is set by these assumptions:<br/>- expected\_storage\_gb: average cluster storage in GB.<br/>- expected\_io\_requests\_per\_month: storage I/O requests, billed only with Aurora Standard.<br/>- backup\_daily\_change\_ratio: share of storage changed per day; backups beyond the free<br/>  allowance (100% of storage) are estimated as storage x ratio x (retention days - 1).<br/>- serverless\_average\_acu: average ACUs per Serverless v2 instance. Null uses the minimum<br/>  capacity, or 0.5 ACU when the minimum is 0.<br/>- serverless\_active\_hours: hours per month Serverless v2 instances run. Null uses 730, or<br/>  160 when the cluster can pause (minimum capacity 0 and no RDS Proxy, which keeps<br/>  instances from pausing).<br/>- log\_ingestion\_gb: CloudWatch Logs ingestion per month (PostgreSQL logs and Enhanced<br/>  Monitoring).<br/>- rds\_proxy\_enabled: include an RDS Proxy from the proxy submodule in front of the cluster.<br/>- cdc\_change\_gb\_per\_day: change records produced per day by the dms or debezium pipeline, in<br/>  GB. It sets Kinesis ingest, channel processing, retention beyond 24 hours, and the raw<br/>  table's growth (one month of changes). | <pre>object({<br/>    enabled                        = bool<br/>    expected_storage_gb            = optional(number, 20)<br/>    expected_io_requests_per_month = optional(number, 10000000)<br/>    backup_daily_change_ratio      = optional(number, 0.05)<br/>    serverless_average_acu         = optional(number)<br/>    serverless_active_hours        = optional(number)<br/>    log_ingestion_gb               = optional(number, 1)<br/>    rds_proxy_enabled              = optional(bool, false)<br/>    cdc_change_gb_per_day          = optional(number, 1)<br/>  })</pre> | <pre>{<br/>  "enabled": true<br/>}</pre> | no |
| <a name="input_data_tags"></a> [data\_tags](#input\_data\_tags) | Additional tags to apply specifically to data storage resources beyond the common tags (usually generated by terraform-external-context). | `map(string)` | `{}` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_encryption_config"></a> [encryption\_config](#input\_encryption\_config) | Configuration object for encryption settings and KMS key management. kms\_key\_id must be a key ARN when create\_kms\_key is false. kms\_key\_deletion\_window\_days applies when environment\_type is None. | <pre>object({<br/>    create_kms_key               = bool<br/>    kms_key_id                   = string<br/>    kms_key_deletion_window_days = number<br/>  })</pre> | <pre>{<br/>  "create_kms_key": true,<br/>  "kms_key_deletion_window_days": 14,<br/>  "kms_key_id": ""<br/>}</pre> | no |
| <a name="input_environment_type"></a> [environment\_type](#input\_environment\_type) | Environment type for resource configuration defaults. Select 'None' to use individual config values. | `string` | `"Development"` | no |
| <a name="input_extensions"></a> [extensions](#input\_extensions) | PostgreSQL extensions to install in the target database during initial SQL setup. Names must be on the module's allowlist (see README); "pgvector" is accepted as an alias for "vector". Removing an entry never drops the extension. | <pre>list(object({<br/>    name    = string<br/>    schema  = optional(string)<br/>    version = optional(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_keep_final_snapshot"></a> [keep\_final\_snapshot](#input\_keep\_final\_snapshot) | Take a final snapshot when the cluster is destroyed. Null uses the environment\_type default: true for<br/>Production and MissionCritical, false otherwise. While true, the module-created KMS key's policy denies<br/>kms:ScheduleKeyDeletion so the key that encrypts the snapshot cannot be deleted: terraform destroy<br/>removes the cluster (taking the snapshot) and then fails at the key. Remove the key from state to<br/>finish, or set this to false and apply before destroying to delete the key with the cluster. | `bool` | `null` | no |
| <a name="input_monitoring_config"></a> [monitoring\_config](#input\_monitoring\_config) | Enhanced Monitoring and Performance Insights. enabled = null takes the environment default (on for Production and MissionCritical). interval\_seconds overrides the Enhanced Monitoring interval. | <pre>object({<br/>    enabled          = optional(bool)<br/>    interval_seconds = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_network_config"></a> [network\_config](#input\_network\_config) | Network placement and access. By default everything is found by the <networktags\_name> tag.<br/>- vpc\_id: the VPC. Empty uses the VPC tagged <networktags\_name> = "standard", or the VPC of<br/>  subnet\_ids when those are given.<br/>- subnet\_ids: explicit database subnet IDs. Empty uses the VPC's subnets tagged<br/>  <networktags\_name> = "database".<br/>- client\_subnet\_ids: subnets for the database clients the module runs (password rotation function,<br/>  DMS replication instance, Debezium tasks). Empty uses the VPC's subnets tagged<br/>  <networktags\_name> = "nonroutable". They must reach AWS APIs through the VPC's endpoints or NAT;<br/>  the module creates no VPC endpoints.<br/>- allowed\_security\_group\_ids: security groups admitted on the database port. Empty by default.<br/>- allowed\_cidr\_blocks: IPv4 CIDR blocks admitted on the database port. Empty by default. | <pre>object({<br/>    vpc_id                     = optional(string, "")<br/>    subnet_ids                 = optional(list(string), [])<br/>    client_subnet_ids          = optional(list(string), [])<br/>    allowed_security_group_ids = optional(list(string), [])<br/>    allowed_cidr_blocks        = optional(list(string), [])<br/>  })</pre> | `{}` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key used for network classification. The VPC is found by the value 'standard', database subnets by 'database', client subnets (Lambda, ECS, DMS) by 'nonroutable'. | `string` | `"NetworkTags"` | no |
| <a name="input_setup_config"></a> [setup\_config](#input\_setup\_config) | Initial SQL setup through the RDS Data API.<br/>- data\_api\_enabled: turn on the Data API even when no setup is requested (for your own tooling).<br/>- additional\_sql\_statements: statements run after users, grants and extensions. They are stored in<br/>  plan output, so they must never contain credentials, and must be safe to run more than once. | <pre>object({<br/>    data_api_enabled          = optional(bool, false)<br/>    additional_sql_statements = optional(list(string), [])<br/>  })</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources (usually generated by terraform-external-context). | `map(string)` | `{}` | no |
| <a name="input_users_config"></a> [users\_config](#input\_users\_config) | Database users created by the initial SQL setup.<br/>- app\_users: map of user name to access ("read\_write" \| "read\_only", default "read\_write"),<br/>  auth ("iam" \| "password", default "iam") and schemas (default ["public"]).<br/>  Password users get a Secrets Manager secret rotated by the password rotator submodule and connect<br/>  directly to the cluster (the proxy submodule supports IAM only).<br/>- human\_users: map of user name to access (default "read\_only") and schemas, IAM login only.<br/>- password\_rotation\_days: rotation schedule for password users.<br/>- secretsmanager\_egress\_cidr\_blocks: where the rotator reaches the Secrets Manager API on 443.<br/>  Null allows 0.0.0.0/0, which covers both the VPC's Secrets Manager endpoint and the public<br/>  endpoint through NAT. List the endpoint's CIDRs to narrow it. | <pre>object({<br/>    app_users = optional(map(object({<br/>      access  = optional(string, "read_write")<br/>      auth    = optional(string, "iam")<br/>      schemas = optional(list(string), ["public"])<br/>    })), {})<br/>    human_users = optional(map(object({<br/>      access  = optional(string, "read_only")<br/>      schemas = optional(list(string), ["public"])<br/>    })), {})<br/>    password_rotation_days            = optional(number, 30)<br/>    secretsmanager_egress_cidr_blocks = optional(list(string))<br/>  })</pre> | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_alarm_topic_arn"></a> [alarm\_topic\_arn](#output\_alarm\_topic\_arn) | ARN of the SNS topic receiving alarms and availability notifications. Empty when alarms are off. |
| <a name="output_alarm_topic_name"></a> [alarm\_topic\_name](#output\_alarm\_topic\_name) | Name of the SNS topic created by the module. Empty when a topic was supplied or alarms are off. |
| <a name="output_app_user_connect_arns"></a> [app\_user\_connect\_arns](#output\_app\_user\_connect\_arns) | Map of IAM-auth app user name to the rds-db:connect resource ARN to grant to its IAM role |
| <a name="output_cdc_dlq_bucket_name"></a> [cdc\_dlq\_bucket\_name](#output\_cdc\_dlq\_bucket\_name) | Bucket receiving change records the channel could not deliver (dms and debezium) |
| <a name="output_cdc_log_group_name"></a> [cdc\_log\_group\_name](#output\_cdc\_log\_group\_name) | Log group of the pipeline: the Debezium task, or the delivery channel for dms (DMS task logs are in dms-tasks-<instance>) |
| <a name="output_cdc_mode"></a> [cdc\_mode](#output\_cdc\_mode) | Active change data capture mode: none, external, dms or debezium |
| <a name="output_cdc_pipeline_id"></a> [cdc\_pipeline\_id](#output\_cdc\_pipeline\_id) | DMS replication task ARN or ECS service ARN of the change producer |
| <a name="output_cdc_pipeline_security_group_id"></a> [cdc\_pipeline\_security\_group\_id](#output\_cdc\_pipeline\_security\_group\_id) | Security group of the pipeline (dms and debezium) |
| <a name="output_cdc_publication_name"></a> [cdc\_publication\_name](#output\_cdc\_publication\_name) | Publication covering the captured tables |
| <a name="output_cdc_replication_secret_arn"></a> [cdc\_replication\_secret\_arn](#output\_cdc\_replication\_secret\_arn) | ARN of the rotated secret holding the replication user's credentials (username, password, host, port, dbname) |
| <a name="output_cdc_replication_username"></a> [cdc\_replication\_username](#output\_cdc\_replication\_username) | Database user with the rds\_replication role. After a rotation the secret may hold its alternate, <name>\_clone. |
| <a name="output_cdc_source_endpoint"></a> [cdc\_source\_endpoint](#output\_cdc\_source\_endpoint) | Writer endpoint and port to replicate from. Logical replication only works against the writer. |
| <a name="output_cdc_stream_arn"></a> [cdc\_stream\_arn](#output\_cdc\_stream\_arn) | ARN of the Kinesis change stream (dms and debezium) |
| <a name="output_cdc_stream_name"></a> [cdc\_stream\_name](#output\_cdc\_stream\_name) | Name of the Kinesis change stream (dms and debezium) |
| <a name="output_cdc_table_name"></a> [cdc\_table\_name](#output\_cdc\_table\_name) | Name of the raw change table, created by the channel on first delivery (dms and debezium) |
| <a name="output_cdc_table_namespace"></a> [cdc\_table\_namespace](#output\_cdc\_table\_namespace) | Table bucket namespace of the raw change table (dms and debezium) |
| <a name="output_cluster_arn"></a> [cluster\_arn](#output\_cluster\_arn) | ARN of the Aurora PostgreSQL cluster |
| <a name="output_cluster_id"></a> [cluster\_id](#output\_cluster\_id) | Identifier of the Aurora PostgreSQL cluster |
| <a name="output_cluster_resource_id"></a> [cluster\_resource\_id](#output\_cluster\_resource\_id) | Region-unique, immutable resource ID of the cluster, used in rds-db:connect IAM policies |
| <a name="output_cost_breakdown"></a> [cost\_breakdown](#output\_cost\_breakdown) | Detailed breakdown of monthly costs by service |
| <a name="output_database_name"></a> [database\_name](#output\_database\_name) | Database the initial SQL setup ran in |
| <a name="output_engine_version_actual"></a> [engine\_version\_actual](#output\_engine\_version\_actual) | Running engine version of the cluster |
| <a name="output_human_user_connect_arns"></a> [human\_user\_connect\_arns](#output\_human\_user\_connect\_arns) | Map of human user name to the rds-db:connect resource ARN to grant to their IAM identity |
| <a name="output_instance_ids"></a> [instance\_ids](#output\_instance\_ids) | Map of instance key (01, 02, ...) to DB instance identifier. The writer is whichever instance Aurora creates first; use cluster\_endpoint for writes. |
| <a name="output_kms_alias_name"></a> [kms\_alias\_name](#output\_kms\_alias\_name) | Name of the KMS key alias |
| <a name="output_kms_key_arn"></a> [kms\_key\_arn](#output\_kms\_key\_arn) | ARN of the KMS key used for encryption |
| <a name="output_kms_key_id"></a> [kms\_key\_id](#output\_kms\_key\_id) | ID of the KMS key used for encryption |
| <a name="output_master_secret_arn"></a> [master\_secret\_arn](#output\_master\_secret\_arn) | ARN of the RDS-managed Secrets Manager secret holding the master credentials |
| <a name="output_monthly_cost_estimate"></a> [monthly\_cost\_estimate](#output\_monthly\_cost\_estimate) | Estimated monthly cost in USD for module resources |
| <a name="output_password_user_secret_arns"></a> [password\_user\_secret\_arns](#output\_password\_user\_secret\_arns) | Map of password app user name to the ARN of its rotated Secrets Manager secret |
| <a name="output_port"></a> [port](#output\_port) | Port the cluster listens on |
| <a name="output_reader_endpoint"></a> [reader\_endpoint](#output\_reader\_endpoint) | Load-balanced reader endpoint. Resolves to the writer when there are no readers. |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | Security group attached to the cluster. Add ingress rules to it for additional consumers. |
| <a name="output_subnet_ids"></a> [subnet\_ids](#output\_subnet\_ids) | Database subnet IDs the cluster is placed in |
| <a name="output_vpc_id"></a> [vpc\_id](#output\_vpc\_id) | ID of the VPC containing the cluster |
| <a name="output_writer_endpoint"></a> [writer\_endpoint](#output\_writer\_endpoint) | Cluster (writer) endpoint |
<!-- END_TF_DOCS -->

## License

This project is licensed under the Apache License, Version 2.0 - see the [LICENSE](LICENSE) file for details.
