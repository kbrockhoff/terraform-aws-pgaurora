# CDC Kinesis delivery submodule (internal)

Shared by [`cdc-dms`](../cdc-dms) and [`cdc-debezium`](../cdc-debezium); not meant to be called directly.
It takes change records from a pipeline and lands them in an S3 Tables table, by one of two methods
(`delivery_method`): `channel` (Debezium) or `firehose` (DMS, whose records need reshaping). Both use:

- an on-demand Kinesis data stream `<name_prefix>-cdc-<pipeline>`, encrypted with the module key, with an
  optional resource policy for `subscriber_principal_arns` that read the stream directly
- a dead-letter bucket for records that cannot be delivered, private, KMS-encrypted and expiring after
  90 days
- a log group `/aws/cdc/<name_prefix>/<pipeline>/<method>`, and alarms on data freshness and failed rows
  (plus dead-letter deliveries for a channel)

`channel` adds:

- a Glue schema registry and JSON schema (`schemas/*.json` of the calling module) that the channel uses to
  type the Iceberg columns
- a Kinesis channel (`awscc_kinesis_channel`) delivering to `<namespace>.<table_name>` in the table bucket,
  with ZSTD compression, hourly partitions on `partition_source_column` (a top-level date-time field; the
  channel rejects nested ones) and `data_freshness_seconds` buffering, and its IAM role

`firehose` adds:

- a Python Lambda (`firehose.transform_source_path`, outside the VPC) that turns each record into one row
- a Data Firehose stream reading the Kinesis stream and writing `<namespace>.<table_name>` through the
  account's S3 Tables catalog integration (`s3tablescatalog/<bucket>`), backing failed rows up to the
  dead-letter bucket, and its IAM role
- the table, created at apply from `firehose.table_metadata_json`, and Lake Formation grants for the
  Firehose role on it when `firehose.catalog_access = "lake_formation"`

The namespace is created at apply time (`scripts/table-lifecycle.sh`, AWS CLI), and so is the Firehose
table. A channel's table is created by the channel on its first delivery. It is a service-managed streaming table: its columns follow the Glue
schema and cannot be altered in place, and Kinesis owns its writes. Changing `table_name`, `namespace`,
the partition column or the schema recreates the channel, and the new channel writes a new table; the old
one is kept for history (or removed with `remove_table_on_destroy`). On destroy the table and namespace are kept unless
`remove_table_on_destroy` is true, so raw history survives a pipeline rebuild.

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
| <a name="provider_archive"></a> [archive](#provider\_archive) | 2.8.1 |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |
| <a name="provider_awscc"></a> [awscc](#provider\_awscc) | 1.112.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_log_group.channel](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_group.transform](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_stream.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_stream) | resource |
| [aws_cloudwatch_metric_alarm.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_glue_registry.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/glue_registry) | resource |
| [aws_glue_schema.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/glue_schema) | resource |
| [aws_iam_role.channel](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.transform](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.channel](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.firehose](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.transform](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_kinesis_firehose_delivery_stream.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kinesis_firehose_delivery_stream) | resource |
| [aws_kinesis_resource_policy.stream](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kinesis_resource_policy) | resource |
| [aws_kinesis_stream.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kinesis_stream) | resource |
| [aws_lakeformation_permissions.firehose_database](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lakeformation_permissions) | resource |
| [aws_lakeformation_permissions.firehose_table](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lakeformation_permissions) | resource |
| [aws_lambda_function.transform](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) | resource |
| [aws_s3_bucket.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_ownership_controls.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.dlq](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |
| [awscc_kinesis_channel.this](https://registry.terraform.io/providers/hashicorp/awscc/latest/docs/resources/kinesis_channel) | resource |
| [terraform_data.table](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of the customer managed KMS key encrypting the stream, the DLQ, the logs and the delivered table | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Prefix for resource names, usually the parent cluster's name\_prefix | `string` | n/a | yes |
| <a name="input_namespace"></a> [namespace](#input\_namespace) | Namespace in the table bucket. Created if it does not exist and left in place on destroy unless remove\_table\_on\_destroy is true and it is empty. | `string` | n/a | yes |
| <a name="input_pipeline"></a> [pipeline](#input\_pipeline) | Name of the change producer (dms or debezium), used in resource names | `string` | n/a | yes |
| <a name="input_table_bucket_arn"></a> [table\_bucket\_arn](#input\_table\_bucket\_arn) | ARN of the S3 table bucket the raw table is written to | `string` | n/a | yes |
| <a name="input_table_name"></a> [table\_name](#input\_table\_name) | Name of the raw streaming table. The channel creates it on first delivery. | `string` | n/a | yes |
| <a name="input_alarms"></a> [alarms](#input\_alarms) | Delivery alarms: enabled, the SNS topic to notify, and the freshness threshold in seconds | <pre>object({<br/>    enabled                     = optional(bool, false)<br/>    sns_topic_arn               = optional(string, "")<br/>    freshness_threshold_seconds = optional(number, 900)<br/>  })</pre> | `{}` | no |
| <a name="input_data_freshness_seconds"></a> [data\_freshness\_seconds](#input\_data\_freshness\_seconds) | How long the channel buffers records before committing them to the table, 300 to 900 | `number` | `300` | no |
| <a name="input_data_tags"></a> [data\_tags](#input\_data\_tags) | Additional tags for resources that hold change data (stream, DLQ bucket) | `map(string)` | `{}` | no |
| <a name="input_delivery_method"></a> [delivery\_method](#input\_delivery\_method) | How records reach the table: channel (Kinesis channel to a streaming table) or firehose (Lambda transform and Data Firehose) | `string` | `"channel"` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_firehose"></a> [firehose](#input\_firehose) | firehose only:<br/>- table\_metadata\_json: S3 Tables CreateTable metadata ({"iceberg": {"schemaV2": ..., "partitionSpec": ...}}).<br/>  The module creates the table with it; Firehose writes rows whose JSON keys match its columns.<br/>- transform\_source\_path: Python file with handler(event, context), the Firehose record transform that<br/>  turns each stream record into one such row.<br/>- catalog\_access: how the account's S3 Tables catalog integration controls access. lake\_formation (the<br/>  default) grants the Firehose role on the table, which needs a deployer allowed to grant Lake Formation<br/>  permissions; iam relies on the role's IAM policy alone. | <pre>object({<br/>    table_metadata_json   = string<br/>    transform_source_path = string<br/>    catalog_access        = optional(string, "lake_formation")<br/>  })</pre> | `null` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | Retention of the channel's CloudWatch log group | `number` | `30` | no |
| <a name="input_partition_source_column"></a> [partition\_source\_column](#input\_partition\_source\_column) | channel only: top-level date-time column the table is partitioned on by hour (TIME\_HOUR). The channel rejects nested fields. | `string` | `null` | no |
| <a name="input_remove_table_on_destroy"></a> [remove\_table\_on\_destroy](#input\_remove\_table\_on\_destroy) | Delete the raw table (and the namespace, if it is then empty) when this module is destroyed | `bool` | `false` | no |
| <a name="input_schema_definition"></a> [schema\_definition](#input\_schema\_definition) | channel only: JSON Schema document the channel validates records against. Fields it does not declare are dropped. | `string` | `null` | no |
| <a name="input_stream_retention_hours"></a> [stream\_retention\_hours](#input\_stream\_retention\_hours) | Retention of the Kinesis stream, 24 to 8760 hours | `number` | `24` | no |
| <a name="input_subscriber_principal_arns"></a> [subscriber\_principal\_arns](#input\_subscriber\_principal\_arns) | IAM principals granted read access to the stream through its resource policy | `list(string)` | `[]` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags applied to every resource | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_alarm_metric_dimensions"></a> [alarm\_metric\_dimensions](#output\_alarm\_metric\_dimensions) | Namespace and dimensions of the DeliveryToIceberg metrics: AWS/Kinesis per channel, or AWS/Firehose per delivery stream |
| <a name="output_channel_arn"></a> [channel\_arn](#output\_channel\_arn) | ARN of the Kinesis channel delivering to S3 Tables (channel method) |
| <a name="output_channel_name"></a> [channel\_name](#output\_channel\_name) | Name of the Kinesis channel (channel method) |
| <a name="output_delivery_method"></a> [delivery\_method](#output\_delivery\_method) | How records reach the table: channel or firehose |
| <a name="output_dlq_bucket_arn"></a> [dlq\_bucket\_arn](#output\_dlq\_bucket\_arn) | ARN of the dead-letter bucket |
| <a name="output_dlq_bucket_name"></a> [dlq\_bucket\_name](#output\_dlq\_bucket\_name) | Name of the dead-letter bucket |
| <a name="output_firehose_arn"></a> [firehose\_arn](#output\_firehose\_arn) | ARN of the Data Firehose stream delivering to S3 Tables (firehose method) |
| <a name="output_log_group_name"></a> [log\_group\_name](#output\_log\_group\_name) | CloudWatch log group of the channel or Firehose stream |
| <a name="output_namespace"></a> [namespace](#output\_namespace) | Table bucket namespace of the raw table |
| <a name="output_schema_arn"></a> [schema\_arn](#output\_schema\_arn) | ARN of the Glue schema the channel validates records against (channel method) |
| <a name="output_stream_arn"></a> [stream\_arn](#output\_stream\_arn) | ARN of the change stream |
| <a name="output_stream_name"></a> [stream\_name](#output\_stream\_name) | Name of the change stream |
| <a name="output_table_name"></a> [table\_name](#output\_table\_name) | Name of the raw streaming table |
| <a name="output_transform_function_name"></a> [transform\_function\_name](#output\_transform\_function\_name) | Lambda function that reshapes records for Firehose (firehose method) |
<!-- END_TF_DOCS -->
