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

The parent's usage assumptions (storage, I/O, serverless capacity, log volume, proxy) and their
defaults are documented with `cost_estimation_config` in the parent README.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50, < 7.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |

## Modules

No modules.

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_region"></a> [region](#input\_region) | AWS region where the parent module deploys its resources, e.g. us-west-2 | `string` | n/a | yes |
| <a name="input_aurora_backup_storage_gb"></a> [aurora\_backup\_storage\_gb](#input\_aurora\_backup\_storage\_gb) | Backup storage in GB beyond the free allowance (100% of cluster storage) | `number` | `0` | no |
| <a name="input_aurora_compute_model"></a> [aurora\_compute\_model](#input\_aurora\_compute\_model) | Compute model of the cluster, serverless or provisioned. Selects RDS Proxy pricing per ACU or per vCPU. | `string` | `"provisioned"` | no |
| <a name="input_aurora_instance_class"></a> [aurora\_instance\_class](#input\_aurora\_instance\_class) | Provisioned instance class to price, e.g. db.r8g.large. Used only when aurora\_instance\_hours is above zero. | `string` | `"db.r8g.large"` | no |
| <a name="input_aurora_instance_hours"></a> [aurora\_instance\_hours](#input\_aurora\_instance\_hours) | Provisioned instance hours per month across all instances, e.g. 730 per always-on instance | `number` | `0` | no |
| <a name="input_aurora_io_optimized"></a> [aurora\_io\_optimized](#input\_aurora\_io\_optimized) | Price the cluster with the Aurora I/O-Optimized storage configuration instead of Aurora Standard | `bool` | `false` | no |
| <a name="input_aurora_io_requests"></a> [aurora\_io\_requests](#input\_aurora\_io\_requests) | Storage I/O requests per month. Ignored when aurora\_io\_optimized is true. | `number` | `0` | no |
| <a name="input_aurora_serverless_acu_hours"></a> [aurora\_serverless\_acu\_hours](#input\_aurora\_serverless\_acu\_hours) | Serverless v2 ACU-hours per month across all instances | `number` | `0` | no |
| <a name="input_aurora_storage_gb"></a> [aurora\_storage\_gb](#input\_aurora\_storage\_gb) | Average cluster storage in GB | `number` | `0` | no |
| <a name="input_cloudwatch_alarm_count"></a> [cloudwatch\_alarm\_count](#input\_cloudwatch\_alarm\_count) | Number of standard resolution CloudWatch alarm metrics; an anomaly detection alarm counts as 3 | `number` | `0` | no |
| <a name="input_cloudwatch_log_ingestion_gb"></a> [cloudwatch\_log\_ingestion\_gb](#input\_cloudwatch\_log\_ingestion\_gb) | CloudWatch Logs ingestion per month in GB | `number` | `0` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_kms_key_count"></a> [kms\_key\_count](#input\_kms\_key\_count) | Number of KMS keys | `number` | `0` | no |
| <a name="input_lambda_duration_gb_seconds"></a> [lambda\_duration\_gb\_seconds](#input\_lambda\_duration\_gb\_seconds) | Lambda duration per month in GB-seconds (memory in GB times seconds) | `number` | `0` | no |
| <a name="input_lambda_requests"></a> [lambda\_requests](#input\_lambda\_requests) | Lambda invocations per month | `number` | `0` | no |
| <a name="input_rds_proxy_monthly_hours"></a> [rds\_proxy\_monthly\_hours](#input\_rds\_proxy\_monthly\_hours) | Hours per month an RDS Proxy fronts the cluster, e.g. 730, or 0 for no proxy | `number` | `0` | no |
| <a name="input_secretsmanager_secret_count"></a> [secretsmanager\_secret\_count](#input\_secretsmanager\_secret\_count) | Number of Secrets Manager secrets | `number` | `0` | no |
| <a name="input_sns_requests"></a> [sns\_requests](#input\_sns\_requests) | SNS publish requests per month | `number` | `0` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_cost_breakdown"></a> [cost\_breakdown](#output\_cost\_breakdown) | Detailed breakdown of monthly costs by service |
| <a name="output_monthly_cost_estimate"></a> [monthly\_cost\_estimate](#output\_monthly\_cost\_estimate) | Total estimated monthly cost in USD for module resources |
<!-- END_TF_DOCS -->    