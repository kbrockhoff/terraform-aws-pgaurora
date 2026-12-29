# Cost Estimation Terraform Module

Estimates the monthly on-demand cost in USD of the resources the parent module provisions, using
live prices from the AWS Pricing API.

The parent passes a provider pinned to `us-east-1`, where the Pricing API is available, and the
`region` it deploys to. Each price is looked up by `regionCode` with filters validated to match
exactly one product in every region.

## Components

| `cost_breakdown` key | Price | Quantity input |
| -------------------- | ----- | -------------- |
| `aurora_instance_hours` | Provisioned instance-hour for `aurora_instance_class`, Standard or I/O-Optimized | `aurora_instance_hours` |
| `aurora_serverless_acu_hours` | Serverless v2 ACU-hour, Standard or I/O-Optimized | `aurora_serverless_acu_hours` |
| `aurora_storage` | Cluster storage GB-month, Standard or I/O-Optimized | `aurora_storage_gb` |
| `aurora_io_requests` | Storage I/O request (Standard only) | `aurora_io_requests` |
| `aurora_backup_storage` | Backup storage GB-month | `aurora_backup_storage_gb` |
| `rds_proxy_capacity` | RDS Proxy vCPU-hour (provisioned) or ACU-hour (Serverless v2) | `rds_proxy_monthly_hours` |
| `secretsmanager_secrets` | Secret-month | `secretsmanager_secret_count` |
| `lambda_requests` | Lambda request | `lambda_requests` |
| `lambda_duration` | Lambda GB-second, x86_64 | `lambda_duration_gb_seconds` |
| `kms_keys` | Customer managed key-month | `kms_key_count` |
| `cloudwatch_log_ingestion` | Standard log class ingestion GB | `cloudwatch_log_ingestion_gb` |
| `cloudwatch_alarms` | Standard resolution alarm metric-month | `cloudwatch_alarm_count` |
| `sns_requests` | SNS publish request | `sns_requests` |
| `aurora_cdc_writer_floor` | Serverless v2 ACU-hour, for the writer and tier-1 readers of a CDC cluster held at 0.5 ACU instead of pausing | `aurora_serverless_floor_acu_hours` |
| `dms_instance_hours` | DMS replication instance-hour for `dms_instance_class`, Single-AZ or Multi-AZ (`dms_multi_az`) | `dms_instance_hours` |
| `dms_storage` | DMS replication storage GB-month (gp2) | `dms_storage_gb` |
| `kinesis_stream_hours` | Kinesis on-demand stream-hour | `kinesis_stream_hours` |
| `kinesis_ingest` | Kinesis on-demand GB ingested | `kinesis_ingest_gb` |
| `kinesis_extended_retention` | Kinesis on-demand GB-month retained beyond 24 hours | `kinesis_extended_retention_gb_months` |
| `kinesis_channel_processed` | Kinesis channel (On-demand Standard) GB processed to S3 Tables | `kinesis_channel_processed_gb` |
| `firehose_iceberg_ingest` | Data Firehose GB from a Kinesis stream to Iceberg tables (first tier) | `firehose_iceberg_ingest_gb` |
| `fargate_vcpu_hours` | Fargate vCPU-hour, ARM64 or x86_64 (`fargate_cpu_architecture`) | `fargate_vcpu_hours` |
| `fargate_memory_gb_hours` | Fargate GB-hour, ARM64 or x86_64 | `fargate_memory_gb_hours` |
| `cloudwatch_custom_metrics` | CloudWatch custom metric-month, first paid tier | `cloudwatch_custom_metric_count` |
| `s3tables_storage` | S3 Tables storage GB-month | `s3tables_storage_gb` |

A lookup runs only when its quantity is above zero, so a component the parent does not use
never fails the plan in a region that lacks the product (RDS Proxy is not offered everywhere).

## Assumptions

- On-demand prices only; no Savings Plans, Reserved Instances or account free tiers.
- Tiered prices use the lowest paid tier.
- RDS Proxy capacity follows `aurora_compute_model`: for Serverless v2, the average ACUs
  (`aurora_serverless_acu_hours / 730`) with the 8 ACU minimum; for provisioned clusters, the
  instance class vCPUs (from its pricing product) times the average instance count.
- Performance Insights uses the free 7-day retention, and Database Insights runs in its free
  Standard mode, so neither is priced.
- RDS Data API calls (initial setup only), Extended Support and data transfer are not priced.
- Aurora usagetypes carry a region prefix ("EU-", "USW2-", ...) outside us-east-1. The prefix is
  read from the Aurora Standard storage product, which is unique without it, instead of being
  kept in a region map.
- If a price can't be parsed, a us-east-1 default is used instead.
- CDC pipelines: the stream, the DMS instance or Fargate task and the endpoints run 730 hours. Change
  volume (`cost_estimation_config.cdc_change_gb_per_day`, default 1 GB) is ingested once, processed once
  by the channel, retained beyond 24 hours up to the stream retention, and stored as one month of raw
  table growth (compression, compaction and S3 Tables request and maintenance charges are not priced).
  Kinesis on-demand rounds each record up to 1 KB, which this ignores. The S3 gateway endpoint is free.
  Container Insights metrics and pipeline log ingestion are not priced separately.
- Kinesis channels are not offered in every region (none in mx-central-1 when this was written); DMS
  `c6i` and `r6i` classes are not sold in some regions either. A lookup for such a region fails the plan,
  as would the resource.

- Schema migrations (`modules/schema-migrations`): Fargate ARM64 vCPU and GB hours from runs per month,
  minutes per run and the task size; S3 Standard storage for bundles and snapshots (0.1 GB); ECR storage
  for the cached image (0.3 GB, only with the pull-through cache); log ingestion (0.02 GB); the failure
  alarm; and EventBridge Scheduler invocations for the drift check (30 a month, under the free tier in
  practice, priced at the list rate of USD 1 per million). S3 requests and the ECS cluster are not priced.

The parent's usage assumptions (storage, I/O, serverless capacity, log volume, proxy) and their
defaults are documented with `cost_estimation_config` in the parent README.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_pricing_product.aurora_backup_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.aurora_instance_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.aurora_io_requests](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.aurora_serverless_acu_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.aurora_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.aurora_usage_prefix](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.cloudwatch_alarms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.cloudwatch_custom_metrics](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.cloudwatch_log_ingestion](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.dms_instance_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.dms_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.ecr_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.fargate_memory_gb_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.fargate_vcpu_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.fargate_x86_memory_gb_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.fargate_x86_vcpu_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.firehose_iceberg_ingest](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.kinesis_channel_processed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.kinesis_extended_retention](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.kinesis_ingest](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.kinesis_stream_hours](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.kms_keys](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.lambda_duration](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.lambda_requests](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.rds_proxy_capacity](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.s3_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.s3tables_storage](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.secretsmanager_secrets](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |
| [aws_pricing_product.sns_requests](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/pricing_product) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_aurora_backup_storage_gb"></a> [aurora\_backup\_storage\_gb](#input\_aurora\_backup\_storage\_gb) | Backup storage in GB beyond the free allowance (100% of cluster storage) | `number` | `0` | no |
| <a name="input_aurora_compute_model"></a> [aurora\_compute\_model](#input\_aurora\_compute\_model) | Compute model of the cluster, serverless or provisioned. Selects RDS Proxy pricing per ACU or per vCPU. | `string` | `"provisioned"` | no |
| <a name="input_aurora_instance_class"></a> [aurora\_instance\_class](#input\_aurora\_instance\_class) | Provisioned instance class to price, e.g. db.r8g.large. Used only when aurora\_instance\_hours is above zero. | `string` | `"db.r8g.large"` | no |
| <a name="input_aurora_instance_hours"></a> [aurora\_instance\_hours](#input\_aurora\_instance\_hours) | Provisioned instance hours per month across all instances, e.g. 730 per always-on instance | `number` | `0` | no |
| <a name="input_aurora_io_optimized"></a> [aurora\_io\_optimized](#input\_aurora\_io\_optimized) | Price the cluster with the Aurora I/O-Optimized storage configuration instead of Aurora Standard | `bool` | `false` | no |
| <a name="input_aurora_io_requests"></a> [aurora\_io\_requests](#input\_aurora\_io\_requests) | Storage I/O requests per month. Ignored when aurora\_io\_optimized is true. | `number` | `0` | no |
| <a name="input_aurora_serverless_acu_hours"></a> [aurora\_serverless\_acu\_hours](#input\_aurora\_serverless\_acu\_hours) | Serverless v2 ACU-hours per month across all instances | `number` | `0` | no |
| <a name="input_aurora_serverless_floor_acu_hours"></a> [aurora\_serverless\_floor\_acu\_hours](#input\_aurora\_serverless\_floor\_acu\_hours) | Serverless v2 ACU-hours a CDC-enabled writer runs at its 0.5 ACU floor instead of pausing | `number` | `0` | no |
| <a name="input_aurora_storage_gb"></a> [aurora\_storage\_gb](#input\_aurora\_storage\_gb) | Average cluster storage in GB | `number` | `0` | no |
| <a name="input_cloudwatch_alarm_count"></a> [cloudwatch\_alarm\_count](#input\_cloudwatch\_alarm\_count) | Number of standard resolution CloudWatch alarm metrics; an anomaly detection alarm counts as 3 | `number` | `0` | no |
| <a name="input_cloudwatch_custom_metric_count"></a> [cloudwatch\_custom\_metric\_count](#input\_cloudwatch\_custom\_metric\_count) | CloudWatch custom metrics published in the month (each metric name and dimension set counts once) | `number` | `0` | no |
| <a name="input_cloudwatch_log_ingestion_gb"></a> [cloudwatch\_log\_ingestion\_gb](#input\_cloudwatch\_log\_ingestion\_gb) | CloudWatch Logs ingestion per month in GB | `number` | `0` | no |
| <a name="input_dms_instance_class"></a> [dms\_instance\_class](#input\_dms\_instance\_class) | DMS replication instance class, e.g. dms.t3.small | `string` | `"dms.t3.small"` | no |
| <a name="input_dms_instance_hours"></a> [dms\_instance\_hours](#input\_dms\_instance\_hours) | DMS replication instance hours per month | `number` | `0` | no |
| <a name="input_dms_multi_az"></a> [dms\_multi\_az](#input\_dms\_multi\_az) | Price the DMS replication instance and its storage as Multi-AZ | `bool` | `false` | no |
| <a name="input_dms_storage_gb"></a> [dms\_storage\_gb](#input\_dms\_storage\_gb) | DMS replication instance allocated storage in GB | `number` | `0` | no |
| <a name="input_ecr_storage_gb"></a> [ecr\_storage\_gb](#input\_ecr\_storage\_gb) | GB stored in private ECR repositories (for example cached runner images) | `number` | `0` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_fargate_cpu_architecture"></a> [fargate\_cpu\_architecture](#input\_fargate\_cpu\_architecture) | CPU architecture of the Fargate hours: ARM64 or X86\_64 (Linux) | `string` | `"ARM64"` | no |
| <a name="input_fargate_memory_gb_hours"></a> [fargate\_memory\_gb\_hours](#input\_fargate\_memory\_gb\_hours) | Fargate memory GB-hours per month (architecture: fargate\_cpu\_architecture) | `number` | `0` | no |
| <a name="input_fargate_vcpu_hours"></a> [fargate\_vcpu\_hours](#input\_fargate\_vcpu\_hours) | Fargate vCPU-hours per month (architecture: fargate\_cpu\_architecture) | `number` | `0` | no |
| <a name="input_firehose_iceberg_ingest_gb"></a> [firehose\_iceberg\_ingest\_gb](#input\_firehose\_iceberg\_ingest\_gb) | GB per month Data Firehose reads from a Kinesis stream and delivers to Apache Iceberg tables | `number` | `0` | no |
| <a name="input_kinesis_channel_processed_gb"></a> [kinesis\_channel\_processed\_gb](#input\_kinesis\_channel\_processed\_gb) | GB processed per month by a Kinesis channel delivering to S3 Tables | `number` | `0` | no |
| <a name="input_kinesis_extended_retention_gb_months"></a> [kinesis\_extended\_retention\_gb\_months](#input\_kinesis\_extended\_retention\_gb\_months) | GB-months of on-demand stream data held beyond the included 24 hours (up to 7 days) | `number` | `0` | no |
| <a name="input_kinesis_ingest_gb"></a> [kinesis\_ingest\_gb](#input\_kinesis\_ingest\_gb) | GB written to on-demand Kinesis streams per month | `number` | `0` | no |
| <a name="input_kinesis_stream_hours"></a> [kinesis\_stream\_hours](#input\_kinesis\_stream\_hours) | On-demand Kinesis stream hours per month | `number` | `0` | no |
| <a name="input_kms_key_count"></a> [kms\_key\_count](#input\_kms\_key\_count) | Number of KMS keys | `number` | `0` | no |
| <a name="input_lambda_duration_gb_seconds"></a> [lambda\_duration\_gb\_seconds](#input\_lambda\_duration\_gb\_seconds) | Lambda duration per month in GB-seconds (memory in GB times seconds) | `number` | `0` | no |
| <a name="input_lambda_requests"></a> [lambda\_requests](#input\_lambda\_requests) | Lambda invocations per month | `number` | `0` | no |
| <a name="input_rds_proxy_monthly_hours"></a> [rds\_proxy\_monthly\_hours](#input\_rds\_proxy\_monthly\_hours) | Hours per month an RDS Proxy fronts the cluster, e.g. 730, or 0 for no proxy | `number` | `0` | no |
| <a name="input_region"></a> [region](#input\_region) | AWS region where the parent module deploys its resources, e.g. us-west-2 | `string` | n/a | yes |
| <a name="input_s3_storage_gb"></a> [s3\_storage\_gb](#input\_s3\_storage\_gb) | GB stored in S3 Standard (for example schema migration bundles, results and snapshots) | `number` | `0` | no |
| <a name="input_s3tables_storage_gb"></a> [s3tables\_storage\_gb](#input\_s3tables\_storage\_gb) | GB stored in S3 Tables | `number` | `0` | no |
| <a name="input_scheduler_invocations"></a> [scheduler\_invocations](#input\_scheduler\_invocations) | EventBridge Scheduler invocations per month, priced at the list rate beyond the account-wide free tier | `number` | `0` | no |
| <a name="input_secretsmanager_secret_count"></a> [secretsmanager\_secret\_count](#input\_secretsmanager\_secret\_count) | Number of Secrets Manager secrets | `number` | `0` | no |
| <a name="input_sns_requests"></a> [sns\_requests](#input\_sns\_requests) | SNS publish requests per month | `number` | `0` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_cost_breakdown"></a> [cost\_breakdown](#output\_cost\_breakdown) | Detailed breakdown of monthly costs by service |
| <a name="output_monthly_cost_estimate"></a> [monthly\_cost\_estimate](#output\_monthly\_cost\_estimate) | Total estimated monthly cost in USD for module resources |
<!-- END_TF_DOCS -->    