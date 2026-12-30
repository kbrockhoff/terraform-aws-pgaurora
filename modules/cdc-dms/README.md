# CDC DMS submodule

Streams changes from an Aurora PostgreSQL cluster to an Iceberg table in an S3 table bucket with AWS
Database Migration Service. The root module calls it when `cdc_config.mode = "dms"`; it can also be used on
its own against a cluster prepared for logical replication (mode `external`, or your own setup).

It creates:

- a replication instance (`dms.t3.small` single-AZ for Development, `dms.r6i.large` Multi-AZ for Production)
  in a subnet group over its subnets (by default the VPC tagged `NetworkTags = standard` and its subnets
  tagged `nonroutable`; `network.vpc_id` and `network.subnet_ids` override them), with its own security group. Changing the subnets replaces the
  subnet group, the instance and the task, because DMS will not remove a subnet the instance uses
- a source endpoint for `aurora-postgresql` (TLS `verify-full` against the vendored RDS global CA bundle,
  credentials from the replication secret, `test_decoding` plugin, heartbeat in the `dms_cdc` schema)
- a Kinesis target endpoint (`json-unformatted`, transaction details and before images)
- a `full-load-and-cdc` task (or `cdc` with `initial_snapshot = false`) over the captured schemas and tables
- the shared delivery path ([`cdc-kinesis-delivery`](../cdc-kinesis-delivery), Firehose method): on-demand
  stream, a Lambda record transform (`functions/dms_transform.py`) that adds a top-level `captured_at`
  from `metadata.timestamp`, a Data Firehose stream writing the table through the S3 Tables catalog
  integration, the table itself (`schemas/dms-raw-table.json`, partitioned by hour of `captured_at`),
  and a dead-letter bucket. Firehose runs as `table_writer_role_arn`, created outside the module with
  any Lake Formation grants; the module attaches only its delivery policy to it.
  A Kinesis channel cannot be used: it partitions only on a top-level timestamp, and DMS has none
- no VPC endpoints: the replication instance reaches Secrets Manager and Kinesis (forced to the regional
  hostname) through the VPC's own endpoints or NAT, so place it in subnets that have one of them
- IAM roles for the secret and the stream, and optionally the account-level `dms-vpc-role` and
  `dms-cloudwatch-logs-role` (`replication.create_dms_service_roles`; set it to `false` if the account
  already has them, since they are account-wide and only one stack can own them)
- latency alarms and DMS event subscriptions to the alarm topic, on by default for Production tiers

## How DMS uses the database

DMS creates and owns its replication slot (DMS picks the name), using the `test_decoding` plugin; the
publication the root module creates is used by external tools and Debezium, not by DMS. DDL capture is
off, because it needs event triggers that `rds_replication` users cannot create. On destroy,
`scripts/drop-slots.sh` runs twice through the RDS Data API. Just before the task is deleted, it records
the slot held by a session of the replication users in `<heartbeat_schema>.owned_slots`. After the
task is gone, it drops only the recorded slots, so other slots in the database are never touched. If
the task was stopped at destroy time, no slot is recorded and the slot stays; drop it by hand
(`SELECT pg_drop_replication_slot('<name>')`). `max_slot_wal_keep_size` caps the WAL it can hold
until then.

## Runbooks

- **Task failed or stopped**: check the task's CloudWatch logs and `dms describe-replication-tasks`. A task
  stopped by a credential rotation resumes on restart (`start-replication-task --start-replication-task-type
  resume-processing`), since the endpoint reads the current secret version.
- **Slot lag alarm**: the task is behind or stopped. Restart it, or move to a larger instance class
  (`cdc_config.dms.instance_class`). If the slot is invalidated by the WAL cap, resynchronize: run a
  `reload-target` task restart, which reloads the tables and continues with changes.
- **Upgrading the DMS engine**: set `replication.engine_version` (default `3.6.1`) and apply; DMS upgrades
  the instance in place, and the task resumes afterwards.
- **Records in the dead-letter bucket**: the transform could not parse them, or Firehose could not write
  them (check the `/aws/cdc/<name_prefix>/dms/firehose` and `/transform` log groups). Inspect the
  `errors/` objects and replay the records onto the stream once fixed.
- **Task does not start ("Test connection ... should be successful")**: DMS refuses to start a task while
  the last connection test of its source endpoint failed, even after the cause is fixed. Run
  `aws dms test-connection` for the instance and the source endpoint, then apply again.
- **Firehose delivers nothing and logs nothing**: Firehose retries a Lake Formation denial silently for
  up to an hour. Check CloudTrail for `lakeformation:GetDataAccess` errors from the
  `table_writer_role_arn` role; it needs `ALL` on the table, granted by whoever manages Lake Formation.
  The freshness alarm fires meanwhile.
- **Changing the table layout**: edits to `schemas/dms-raw-table.json` do not alter an existing table
  (the create step keeps a table that exists). Evolve it with Iceberg DDL, or set a new `table_name`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_archive"></a> [archive](#requirement\_archive) | >= 2.4 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |
| <a name="requirement_awscc"></a> [awscc](#requirement\_awscc) | >= 1.112 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_delivery"></a> [delivery](#module\_delivery) | ../cdc-kinesis-delivery | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_metric_alarm.latency](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_dms_certificate.rds](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_certificate) | resource |
| [aws_dms_endpoint.source](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_endpoint) | resource |
| [aws_dms_endpoint.target](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_endpoint) | resource |
| [aws_dms_event_subscription.instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_event_subscription) | resource |
| [aws_dms_event_subscription.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_event_subscription) | resource |
| [aws_dms_replication_instance.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_replication_instance) | resource |
| [aws_dms_replication_subnet_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_replication_subnet_group) | resource |
| [aws_dms_replication_task.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dms_replication_task) | resource |
| [aws_iam_role.dms_cloudwatch_logs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.dms_vpc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.kinesis_target](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.secrets_access](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.kinesis_target](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.secrets_access](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.dms_cloudwatch_logs](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_role_policy_attachment.dms_vpc](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_security_group.pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_vpc_security_group_egress_rule.to_aws_apis](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.to_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.cluster_from_pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [terraform_data.slot_cleanup](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.slot_record](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.source_ready](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.subnets](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of the customer managed KMS key for the stream, the DLQ, the logs, the table and DMS storage | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names, usually the parent cluster's name\_prefix | `string` | n/a | yes |
| <a name="input_source_database"></a> [source\_database](#input\_source\_database) | The Aurora PostgreSQL cluster to capture from.<br/>- cluster\_arn, master\_secret\_arn: used through the RDS Data API to drop the replication slot on destroy.<br/>  The cluster must have the Data API enabled.<br/>- cluster\_security\_group\_id: the cluster's security group; the pipeline is allowed to reach it on port.<br/>- secret\_arn: Secrets Manager secret with username and password keys for a user that has the<br/>  rds\_replication role and SELECT on the captured tables (the root module's cdc\_replicator).<br/>- database\_name: database to capture.<br/>- heartbeat\_schema: existing schema the user can create tables in, for the DMS WAL heartbeat. The<br/>  module also records the slot DMS uses there, so destroy drops only that slot.<br/>- usernames: the users the secret can hold (alternating-users rotation); the slot whose connection<br/>  uses one of them is the pipeline's. | <pre>object({<br/>    cluster_arn               = string<br/>    master_secret_arn         = string<br/>    cluster_security_group_id = string<br/>    secret_arn                = string<br/>    database_name             = string<br/>    port                      = optional(number, 5432)<br/>    heartbeat_schema          = optional(string, "dms_cdc")<br/>    usernames                 = optional(list(string), ["cdc_replicator", "cdc_replicator_clone"])<br/>  })</pre> | n/a | yes |
| <a name="input_table_bucket_arn"></a> [table\_bucket\_arn](#input\_table\_bucket\_arn) | ARN of the S3 table bucket the raw table is written to | `string` | n/a | yes |
| <a name="input_table_writer_role_arn"></a> [table\_writer\_role\_arn](#input\_table\_writer\_role\_arn) | ARN of the externally managed IAM role Data Firehose uses to write the raw table. Its trust policy must<br/>allow firehose.amazonaws.com; Lake Formation grants on the table, when Lake Formation governs the<br/>account's S3 Tables integration, are managed outside this module. The module attaches the delivery<br/>policy (stream read, transform invoke, table write, dead-letter bucket, logs, KMS) to it. | `string` | n/a | yes |
| <a name="input_alarms"></a> [alarms](#input\_alarms) | Pipeline alarms. enabled = null takes the environment default (on for Production and MissionCritical). | <pre>object({<br/>    enabled                   = optional(bool)<br/>    sns_topic_arn             = optional(string, "")<br/>    latency_threshold_seconds = optional(number, 300)<br/>  })</pre> | `{}` | no |
| <a name="input_cluster_ingress"></a> [cluster\_ingress](#input\_cluster\_ingress) | Add the PostgreSQL ingress rule from the pipeline to the cluster security group. The root module adds its own rule, so it sets this to false; set true when using this module standalone. | `bool` | `false` | no |
| <a name="input_data_tags"></a> [data\_tags](#input\_data\_tags) | Additional tags for resources that hold change data | `map(string)` | `{}` | no |
| <a name="input_delivery"></a> [delivery](#input\_delivery) | Raw table and stream settings. Null values take the environment defaults. | <pre>object({<br/>    namespace                 = optional(string)<br/>    table_name                = optional(string, "cdc_raw_dms")<br/>    data_freshness_seconds    = optional(number, 300)<br/>    stream_retention_hours    = optional(number)<br/>    subscriber_principal_arns = optional(list(string), [])<br/>    remove_table_on_destroy   = optional(bool, false)<br/>  })</pre> | `{}` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_environment_type"></a> [environment\_type](#input\_environment\_type) | Environment type for configuration defaults: None, Ephemeral, Development, Testing, UAT, Production, MissionCritical | `string` | `"Development"` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | Retention of the pipeline's CloudWatch log groups | `number` | `30` | no |
| <a name="input_network"></a> [network](#input\_network) | VPC and private subnets the replication instance runs in. Defaults: the VPC tagged <networktags\_name> = standard and its subnets tagged nonroutable; vpc\_id and subnet\_ids override them. The module creates no VPC endpoints: the subnets must reach Secrets Manager and Kinesis through the VPC's own endpoints or NAT. | <pre>object({<br/>    vpc_id     = optional(string, "")<br/>    subnet_ids = optional(list(string), [])<br/>  })</pre> | `{}` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable' | `string` | `"NetworkTags"` | no |
| <a name="input_replication"></a> [replication](#input\_replication) | DMS settings. Null values take the environment defaults.<br/>- instance\_class, multi\_az, allocated\_storage, engine\_version: the replication instance.<br/>- initial\_snapshot: full-load-and-cdc (true) or cdc only (false).<br/>- before\_image\_columns: before image contents, pk-only, non-lob or all.<br/>- create\_dms\_service\_roles: create the account-level dms-vpc-role and dms-cloudwatch-logs-role.<br/>  Set false when they already exist in the account.<br/>- ca\_certificate\_pem: CA bundle for verify-full TLS. Null uses the RDS global bundle shipped with the module. | <pre>object({<br/>    instance_class           = optional(string)<br/>    multi_az                 = optional(bool)<br/>    allocated_storage        = optional(number)<br/>    engine_version           = optional(string, "3.6.1")<br/>    initial_snapshot         = optional(bool, true)<br/>    before_image_columns     = optional(string, "pk-only")<br/>    create_dms_service_roles = optional(bool, true)<br/>    ca_certificate_pem       = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_source_ready"></a> [source\_ready](#input\_source\_ready) | Opaque value the root module sets from the setup SQL and the replication secret's rotation. The producer starts only after it is known, so the database objects and a valid credential exist first. | `string` | `""` | no |
| <a name="input_tables"></a> [tables](#input\_tables) | Tables to capture: whole schemas, schema.table entries, or all = true for every table in the database | <pre>object({<br/>    schemas = optional(list(string), ["public"])<br/>    tables  = optional(list(string), [])<br/>    all     = optional(bool, false)<br/>  })</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_dlq_bucket_name"></a> [dlq\_bucket\_name](#output\_dlq\_bucket\_name) | Name of the dead-letter bucket for undeliverable records |
| <a name="output_firehose_arn"></a> [firehose\_arn](#output\_firehose\_arn) | ARN of the Data Firehose stream writing the raw table |
| <a name="output_log_group_name"></a> [log\_group\_name](#output\_log\_group\_name) | CloudWatch log group of the Firehose delivery. DMS task logs are in dms-tasks-<instance>. |
| <a name="output_namespace"></a> [namespace](#output\_namespace) | Table bucket namespace of the raw table |
| <a name="output_pipeline_id"></a> [pipeline\_id](#output\_pipeline\_id) | Identifier of the change producer (the replication task ARN) |
| <a name="output_replication_instance_arn"></a> [replication\_instance\_arn](#output\_replication\_instance\_arn) | ARN of the DMS replication instance |
| <a name="output_replication_task_arn"></a> [replication\_task\_arn](#output\_replication\_task\_arn) | ARN of the DMS replication task |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | Security group of the replication instance. Admit it on the cluster's database port. |
| <a name="output_stream_arn"></a> [stream\_arn](#output\_stream\_arn) | ARN of the change stream |
| <a name="output_stream_name"></a> [stream\_name](#output\_stream\_name) | Name of the change stream |
| <a name="output_table_name"></a> [table\_name](#output\_table\_name) | Name of the raw streaming table |
| <a name="output_transform_function_name"></a> [transform\_function\_name](#output\_transform\_function\_name) | Lambda function that adds captured\_at to each DMS record for Firehose |
<!-- END_TF_DOCS -->
