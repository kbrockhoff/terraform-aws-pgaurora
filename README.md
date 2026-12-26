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
- **Security by default**: a customer-managed KMS key for storage, secrets, logs and Performance Insights;
  TLS required (`rds.force_ssl = 1`); no ingress unless you list consumers; optional pgAudit logging.
- **Observability**: postgresql log export, Enhanced Monitoring, Performance Insights, metric alarms and
  availability notifications (failover, failure, maintenance, recovery).
- **Submodules**: [`modules/proxy`](modules/proxy) (RDS Proxy, IAM auth),
  [`modules/password-rotator`](modules/password-rotator), [`modules/deployer`](modules/deployer) (CI/CD
  least-privilege policies) and `modules/cost-estimation`.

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

See [`examples/`](examples) for the defaults, complete, proxy, standalone password-rotator and snapshot-restore
configurations.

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
alternates between `<name>` and `<name>_clone`.

Objects created by either role should be owned by `<name>`. When migrating an application, run DDL after
`SET ROLE <name>;` so ownership does not move with each rotation.

The rotation function runs in the database subnets and must reach the Secrets Manager API: either through a
Secrets Manager interface endpoint in the VPC (the default egress rule allows HTTPS to the VPC CIDR) or
through NAT (set `users_config.secretsmanager_egress_cidr_blocks = ["0.0.0.0/0"]`). The function is deployed
from the AWS Serverless Application Repository, which is available in the commercial partition only.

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
never contain credentials, and they must be safe to run more than once.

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
  subnet_ids                = module.db.subnet_ids
  vpc_id                    = module.db.vpc_id
  kms_key_arn               = module.db.kms_key_arn
  iam_user_names            = ["orders_api", "orders_report"]
  reader_endpoint_enabled   = true
}
```

Clients that connect through the proxy need `rds-db:connect` on the proxy-scoped ARNs in the proxy module's
`client_connect_arns` output; `app_user_connect_arns` authorizes direct cluster connections only.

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

The module's own key policy (`kms.tf`) is a working reference.

## Network

The cluster is placed in the subnets tagged `<networktags_name> = "database"` (default tag key
`NetworkTags`), or in `network_config.subnet_ids`. The subnets must span at least 2 Availability Zones, or
3 when there are 2 or more readers. The cluster security group has no ingress rules except those for
`network_config.allowed_security_group_ids` and `allowed_cidr_blocks`, the proxy and the rotation function.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50, < 7.0 |
| <a name="requirement_random"></a> [random](#requirement\_random) | >= 3.7, < 4.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_password_rotator"></a> [password\_rotator](#module\_password\_rotator) | ./modules/password-rotator | n/a |
| <a name="module_pricing"></a> [pricing](#module\_pricing) | ./modules/cost-estimation | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_log_group.postgresql](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_metric_alarm.acu](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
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
| [aws_vpc_security_group_ingress_rule.from_cidr_blocks](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_password_rotator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_security_groups](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [terraform_data.setup](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names. Designed to be generated by terraform-external-context module. Used as the cluster identifier. | `string` | n/a | yes |
| <a name="input_alarms_config"></a> [alarms\_config](#input\_alarms\_config) | Metric alarms and availability notifications. enabled = null takes the environment default (on for Production and MissionCritical). Thresholds are optional overrides. | <pre>object({<br/>    enabled                  = optional(bool)<br/>    create_sns_topic         = optional(bool, true)<br/>    sns_topic_arn            = optional(string, "")<br/>    cpu_percent              = optional(number, 80)<br/>    acu_percent              = optional(number, 90)<br/>    freeable_memory_bytes    = optional(number, 268435456)<br/>    free_local_storage_bytes = optional(number, 2147483648)<br/>    replica_lag_ms           = optional(number, 2000)<br/>    connections_band_width   = optional(number, 2)<br/>  })</pre> | `{}` | no |
| <a name="input_cluster_config"></a> [cluster\_config](#input\_cluster\_config) | Cluster settings. Attributes left null take the environment\_type default.<br/>- engine\_version: PostgreSQL major ("15", "16", "17") or full version ("16.6"). Default "17".<br/>- size\_category: 8G, 32G, 128G or 256G. Selects serverless capacity and provisioned instance class.<br/>- compute\_model: "serverless" or "provisioned".<br/>- instance\_class, min\_capacity, max\_capacity: explicit overrides of the size category mapping.<br/>- reader\_count: number of readers (0-15).<br/>- io\_optimized: use the I/O-Optimized storage billing mode instead of Standard.<br/>- database\_name: initial database to create. Ignored when restoring from a snapshot.<br/>- snapshot\_identifier: ID or ARN of a cluster snapshot to create the cluster from.<br/>- master\_password\_rotation\_days: schedule for the RDS-managed master secret. Null keeps the RDS default.<br/>- cluster\_parameters, instance\_parameters: extra parameter group settings. rds.force\_ssl cannot be overridden. | <pre>object({<br/>    engine_version                = optional(string, "17")<br/>    size_category                 = optional(string, "8G")<br/>    compute_model                 = optional(string)<br/>    instance_class                = optional(string)<br/>    min_capacity                  = optional(number)<br/>    max_capacity                  = optional(number)<br/>    reader_count                  = optional(number)<br/>    io_optimized                  = optional(bool, false)<br/>    database_name                 = optional(string)<br/>    snapshot_identifier           = optional(string)<br/>    deletion_protection           = optional(bool)<br/>    apply_immediately             = optional(bool)<br/>    preferred_backup_window       = optional(string, "07:00-08:00")<br/>    preferred_maintenance_window  = optional(string, "sun:08:30-sun:09:30")<br/>    allow_major_version_upgrade   = optional(bool, false)<br/>    master_password_rotation_days = optional(number)<br/>    cluster_parameters = optional(list(object({<br/>      name         = string<br/>      value        = string<br/>      apply_method = optional(string, "pending-reboot")<br/>    })), [])<br/>    instance_parameters = optional(list(object({<br/>      name         = string<br/>      value        = string<br/>      apply_method = optional(string, "pending-reboot")<br/>    })), [])<br/>  })</pre> | `{}` | no |
| <a name="input_compliance_config"></a> [compliance\_config](#input\_compliance\_config) | Opt-in compliance controls.<br/>- audit\_logging\_enabled: enable pgAudit session logging of DDL and role changes (pgaudit.log = ddl,role), exported to CloudWatch Logs. Object auditing uses the rds\_pgaudit role.<br/>- log\_retention\_days: override the environment default log retention.<br/>- backup\_retention\_days: override the environment default backup retention (the only backup retention override). | <pre>object({<br/>    audit_logging_enabled = optional(bool, false)<br/>    log_retention_days    = optional(number)<br/>    backup_retention_days = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_cost_estimation_config"></a> [cost\_estimation\_config](#input\_cost\_estimation\_config) | Configuration object for monthly cost estimation. Usage the configuration does not determine<br/>is set by these assumptions:<br/>- expected\_storage\_gb: average cluster storage in GB.<br/>- expected\_io\_requests\_per\_month: storage I/O requests, billed only with Aurora Standard.<br/>- backup\_daily\_change\_ratio: share of storage changed per day; backups beyond the free<br/>  allowance (100% of storage) are estimated as storage x ratio x (retention days - 1).<br/>- serverless\_average\_acu: average ACUs per Serverless v2 instance. Null uses the minimum<br/>  capacity, or 0.5 ACU when the minimum is 0.<br/>- serverless\_active\_hours: hours per month Serverless v2 instances run. Null uses 730, or<br/>  160 when the cluster can pause (minimum capacity 0 and no RDS Proxy, which keeps<br/>  instances from pausing).<br/>- log\_ingestion\_gb: CloudWatch Logs ingestion per month (PostgreSQL logs and Enhanced<br/>  Monitoring).<br/>- rds\_proxy\_enabled: include an RDS Proxy from the proxy submodule in front of the cluster. | <pre>object({<br/>    enabled                        = bool<br/>    expected_storage_gb            = optional(number, 20)<br/>    expected_io_requests_per_month = optional(number, 10000000)<br/>    backup_daily_change_ratio      = optional(number, 0.05)<br/>    serverless_average_acu         = optional(number)<br/>    serverless_active_hours        = optional(number)<br/>    log_ingestion_gb               = optional(number, 1)<br/>    rds_proxy_enabled              = optional(bool, false)<br/>  })</pre> | <pre>{<br/>  "enabled": true<br/>}</pre> | no |
| <a name="input_data_tags"></a> [data\_tags](#input\_data\_tags) | Additional tags to apply specifically to data storage resources beyond the common tags (usually generated by terraform-external-context). | `map(string)` | `{}` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_encryption_config"></a> [encryption\_config](#input\_encryption\_config) | Configuration object for encryption settings and KMS key management. kms\_key\_id must be a key ARN when create\_kms\_key is false. kms\_key\_deletion\_window\_days applies when environment\_type is None. | <pre>object({<br/>    create_kms_key               = bool<br/>    kms_key_id                   = string<br/>    kms_key_deletion_window_days = number<br/>  })</pre> | <pre>{<br/>  "create_kms_key": true,<br/>  "kms_key_deletion_window_days": 14,<br/>  "kms_key_id": ""<br/>}</pre> | no |
| <a name="input_environment_type"></a> [environment\_type](#input\_environment\_type) | Environment type for resource configuration defaults. Select 'None' to use individual config values. | `string` | `"Development"` | no |
| <a name="input_extensions"></a> [extensions](#input\_extensions) | PostgreSQL extensions to install in the target database during initial SQL setup. Names must be on the module's allowlist (see README); "pgvector" is accepted as an alias for "vector". Removing an entry never drops the extension. | <pre>list(object({<br/>    name    = string<br/>    schema  = optional(string)<br/>    version = optional(string)<br/>  }))</pre> | `[]` | no |
| <a name="input_keep_final_snapshot"></a> [keep\_final\_snapshot](#input\_keep\_final\_snapshot) | Take a final snapshot when the cluster is destroyed. Null uses the environment\_type default: true for<br/>Production and MissionCritical, false otherwise. While true, the module-created KMS key's policy denies<br/>kms:ScheduleKeyDeletion so the key that encrypts the snapshot cannot be deleted: terraform destroy<br/>removes the cluster (taking the snapshot) and then fails at the key. Remove the key from state to<br/>finish, or set this to false and apply before destroying to delete the key with the cluster. | `bool` | `null` | no |
| <a name="input_monitoring_config"></a> [monitoring\_config](#input\_monitoring\_config) | Enhanced Monitoring and Performance Insights. enabled = null takes the environment default (on for Production and MissionCritical). interval\_seconds overrides the Enhanced Monitoring interval. | <pre>object({<br/>    enabled          = optional(bool)<br/>    interval_seconds = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_network_config"></a> [network\_config](#input\_network\_config) | Network placement and access.<br/>- subnet\_ids: explicit database subnet IDs. Empty uses subnets tagged <networktags\_name> = "database".<br/>- allowed\_security\_group\_ids: security groups admitted on the database port. Empty by default.<br/>- allowed\_cidr\_blocks: IPv4 CIDR blocks admitted on the database port. Empty by default. | <pre>object({<br/>    subnet_ids                 = optional(list(string), [])<br/>    allowed_security_group_ids = optional(list(string), [])<br/>    allowed_cidr_blocks        = optional(list(string), [])<br/>  })</pre> | `{}` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key used for subnet classification. Database subnets are found by the value 'database'. | `string` | `"NetworkTags"` | no |
| <a name="input_setup_config"></a> [setup\_config](#input\_setup\_config) | Initial SQL setup through the RDS Data API.<br/>- data\_api\_enabled: turn on the Data API even when no setup is requested (for your own tooling).<br/>- additional\_sql\_statements: statements run after users, grants and extensions. They are stored in<br/>  plan output, so they must never contain credentials, and must be safe to run more than once. | <pre>object({<br/>    data_api_enabled          = optional(bool, false)<br/>    additional_sql_statements = optional(list(string), [])<br/>  })</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources (usually generated by terraform-external-context). | `map(string)` | `{}` | no |
| <a name="input_users_config"></a> [users\_config](#input\_users\_config) | Database users created by the initial SQL setup.<br/>- app\_users: map of user name to access ("read\_write" \| "read\_only", default "read\_write"),<br/>  auth ("iam" \| "password", default "iam") and schemas (default ["public"]).<br/>  Password users get a Secrets Manager secret rotated by the password rotator submodule and connect<br/>  directly to the cluster (the proxy submodule supports IAM only).<br/>- human\_users: map of user name to access (default "read\_only") and schemas, IAM login only.<br/>- password\_rotation\_days: rotation schedule for password users.<br/>- secretsmanager\_egress\_cidr\_blocks: where the rotator reaches the Secrets Manager API on 443.<br/>  Null uses every IPv4 CIDR associated with the VPC (for a Secrets Manager interface endpoint,<br/>  whose security group must also admit the database subnets on 443). | <pre>object({<br/>    app_users = optional(map(object({<br/>      access  = optional(string, "read_write")<br/>      auth    = optional(string, "iam")<br/>      schemas = optional(list(string), ["public"])<br/>    })), {})<br/>    human_users = optional(map(object({<br/>      access  = optional(string, "read_only")<br/>      schemas = optional(list(string), ["public"])<br/>    })), {})<br/>    password_rotation_days            = optional(number, 30)<br/>    secretsmanager_egress_cidr_blocks = optional(list(string))<br/>  })</pre> | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_alarm_topic_arn"></a> [alarm\_topic\_arn](#output\_alarm\_topic\_arn) | ARN of the SNS topic receiving alarms and availability notifications. Empty when alarms are off. |
| <a name="output_alarm_topic_name"></a> [alarm\_topic\_name](#output\_alarm\_topic\_name) | Name of the SNS topic created by the module. Empty when a topic was supplied or alarms are off. |
| <a name="output_app_user_connect_arns"></a> [app\_user\_connect\_arns](#output\_app\_user\_connect\_arns) | Map of IAM-auth app user name to the rds-db:connect resource ARN to grant to its IAM role |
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
