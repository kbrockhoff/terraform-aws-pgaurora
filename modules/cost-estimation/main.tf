# ----
# AWS Pricing API lookups
#
# aws_pricing_product fails the plan unless its filters match exactly one product, so each
# lookup filters on regionCode plus attributes that are identical in every region. Validate
# new filters against the Pricing API in every supported region before adding them.
# ----

# ----
# Aurora PostgreSQL
#
# Standard and I/O-Optimized products differ only by usagetype, and usagetype carries a region
# prefix outside us-east-1 ("EU-", "USW2-", ...). The Aurora Standard storage product is unique
# without it, so its usagetype supplies the prefix for the other Aurora lookups instead of a
# region map. The prefix is "" in us-east-1.
# ----

data "aws_pricing_product" "aurora_usage_prefix" {
  count = local.pricing_enabled ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  filters {
    field = "productFamily"
    value = "Database Storage"
  }

  filters {
    field = "volumeType"
    value = "General Purpose-Aurora"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Provisioned instance hours for one class, Standard or I/O-Optimized
data "aws_pricing_product" "aurora_instance_hours" {
  count = local.pricing_enabled && var.aurora_instance_hours > 0 ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  # Not usagetype: it abbreviates the size (db.r7g.xlarge is billed as InstanceUsage:db.r7g.xl)
  filters {
    field = "instanceType"
    value = var.aurora_instance_class
  }

  filters {
    field = "storage"
    value = var.aurora_io_optimized ? "Aurora IO Optimization Mode" : "EBS Only"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Serverless v2 capacity (ACU-hours)
data "aws_pricing_product" "aurora_serverless_acu_hours" {
  count = local.pricing_enabled && local.aurora_serverless_lookup ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  filters {
    field = "usagetype"
    value = "${local.aurora_usage_prefix}Aurora:${var.aurora_io_optimized ? "ServerlessV2IOOptimizedUsage" : "ServerlessV2Usage"}"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Cluster storage (GB-month)
data "aws_pricing_product" "aurora_storage" {
  count = local.pricing_enabled && var.aurora_storage_gb > 0 ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  filters {
    field = "usagetype"
    value = "${local.aurora_usage_prefix}Aurora:${var.aurora_io_optimized ? "IO-OptimizedStorageUsage" : "StorageUsage"}"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Storage I/O requests, billed only with Aurora Standard
data "aws_pricing_product" "aurora_io_requests" {
  count = local.pricing_enabled && local.aurora_io_requests > 0 ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  filters {
    field = "usagetype"
    value = "${local.aurora_usage_prefix}Aurora:StorageIOUsage"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Backup storage beyond the free allowance (GB-month)
data "aws_pricing_product" "aurora_backup_storage" {
  count = local.pricing_enabled && var.aurora_backup_storage_gb > 0 ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  filters {
    field = "usagetype"
    value = "${local.aurora_usage_prefix}Aurora:BackupUsage"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# RDS Proxy: per vCPU-hour of provisioned instances, or per ACU-hour for Serverless v2.
# RDS Proxy is not offered in every region, so this lookup runs only when a proxy is assumed.
data "aws_pricing_product" "rds_proxy_capacity" {
  count = local.pricing_enabled && var.rds_proxy_monthly_hours > 0 ? 1 : 0

  service_code = "AmazonRDS"

  filters {
    field = "databaseEngine"
    value = "Aurora PostgreSQL"
  }

  filters {
    field = "productFamily"
    value = "RDSProxy"
  }

  filters {
    field = local.rds_proxy_serverless ? "acu" : "vcpu"
    value = "1"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# ----
# Secrets and rotation
# ----

data "aws_pricing_product" "secretsmanager_secrets" {
  count = local.pricing_enabled && var.secretsmanager_secret_count > 0 ? 1 : 0

  service_code = "AWSSecretsManager"

  filters {
    field = "productFamily"
    value = "Secret"
  }

  filters {
    field = "group"
    value = "AWSSecretsManager-Secret"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

data "aws_pricing_product" "lambda_requests" {
  count = local.pricing_enabled && var.lambda_requests > 0 ? 1 : 0

  service_code = "AWSLambda"

  filters {
    field = "productFamily"
    value = "Serverless"
  }

  filters {
    field = "group"
    value = "AWS-Lambda-Requests"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# x86_64 duration, the architecture of the rotation application
data "aws_pricing_product" "lambda_duration" {
  count = local.pricing_enabled && var.lambda_duration_gb_seconds > 0 ? 1 : 0

  service_code = "AWSLambda"

  filters {
    field = "productFamily"
    value = "Serverless"
  }

  filters {
    field = "group"
    value = "AWS-Lambda-Duration"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# ----
# Encryption, logs and alarms
# ----

data "aws_pricing_product" "kms_keys" {
  count = local.pricing_enabled && var.kms_key_count > 0 ? 1 : 0

  service_code = "AWSKMS"

  filters {
    field = "productFamily"
    value = "Encryption Key"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Standard log class ingestion (not vended, Infrequent Access or OpenTelemetry logs)
data "aws_pricing_product" "cloudwatch_log_ingestion" {
  count = local.pricing_enabled && var.cloudwatch_log_ingestion_gb > 0 ? 1 : 0

  service_code = "AmazonCloudWatch"

  filters {
    field = "productFamily"
    value = "Data Payload"
  }

  filters {
    field = "group"
    value = "Ingested Logs"
  }

  filters {
    field = "groupDescription"
    value = "Existing system, application, and custom log files"
  }

  filters {
    field = "version"
    value = "Current"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Standard resolution metric alarms
data "aws_pricing_product" "cloudwatch_alarms" {
  count = local.pricing_enabled && var.cloudwatch_alarm_count > 0 ? 1 : 0

  service_code = "AmazonCloudWatch"

  filters {
    field = "productFamily"
    value = "Alarm"
  }

  filters {
    field = "group"
    value = "Alarm"
  }

  filters {
    field = "alarmType"
    value = "Standard"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

data "aws_pricing_product" "sns_requests" {
  count = local.pricing_enabled && var.sns_requests > 0 ? 1 : 0

  service_code = "AmazonSNS"

  filters {
    field = "productFamily"
    value = "API Request"
  }

  filters {
    field = "group"
    value = "SNS-Requests-Tier1"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# ----
# Change data capture pipelines (dms and debezium modes)
# ----

# DMS replication instance hours, Single-AZ or Multi-AZ
data "aws_pricing_product" "dms_instance_hours" {
  count = local.pricing_enabled && var.dms_instance_hours > 0 ? 1 : 0

  service_code = "AWSDatabaseMigrationSvc"

  filters {
    field = "productFamily"
    value = "Replication Server"
  }

  filters {
    field = "instanceType"
    value = trimprefix(var.dms_instance_class, "dms.")
  }

  filters {
    field = "availabilityZone"
    value = var.dms_multi_az ? "Multiple" : "Single"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# DMS replication instance storage (GB-month, gp2)
data "aws_pricing_product" "dms_storage" {
  count = local.pricing_enabled && var.dms_storage_gb > 0 ? 1 : 0

  service_code = "AWSDatabaseMigrationSvc"

  filters {
    field = "productFamily"
    value = "Replication Storage"
  }

  filters {
    field = "availabilityZone"
    value = var.dms_multi_az ? "Multiple" : "Single"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Kinesis Data Streams on-demand stream hours
data "aws_pricing_product" "kinesis_stream_hours" {
  count = local.pricing_enabled && var.kinesis_stream_hours > 0 ? 1 : 0

  service_code = "AmazonKinesis"

  filters {
    field = "operation"
    value = "OnDemandStreamHr"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Kinesis Data Streams on-demand data ingested (GB)
data "aws_pricing_product" "kinesis_ingest" {
  count = local.pricing_enabled && var.kinesis_ingest_gb > 0 ? 1 : 0

  service_code = "AmazonKinesis"

  filters {
    field = "operation"
    value = "OnDemandDataIngested"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Kinesis Data Streams on-demand retention beyond 24 hours, up to 7 days (GB-month)
data "aws_pricing_product" "kinesis_extended_retention" {
  count = local.pricing_enabled && var.kinesis_extended_retention_gb_months > 0 ? 1 : 0

  service_code = "AmazonKinesis"

  filters {
    field = "operation"
    value = "OnDemandExtendedRetentionByteHrs"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Kinesis channel (On-demand Standard) data processed into an S3 Tables destination (GB)
data "aws_pricing_product" "kinesis_channel_processed" {
  count = local.pricing_enabled && var.kinesis_channel_processed_gb > 0 ? 1 : 0

  service_code = "AmazonKinesis"

  filters {
    field = "on-demandCapacityMode"
    value = "On-demand Standard"
  }

  filters {
    field = "data-channel-destination"
    value = "S3TablesDestination"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Data Firehose from a Kinesis stream to Apache Iceberg Tables (GB ingested, first tier)
data "aws_pricing_product" "firehose_iceberg_ingest" {
  count = local.pricing_enabled && var.firehose_iceberg_ingest_gb > 0 ? 1 : 0

  service_code = "AmazonKinesisFirehose"

  filters {
    field = "group"
    value = "Batch Processing"
  }

  filters {
    field = "operation"
    value = "GetKinesisRecords"
  }

  filters {
    field = "description"
    value = "Per GB of data ingested or delivered to Apache Iceberg Tables from Kinesis Streams"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Fargate ARM64 vCPU hours. Also the source of the x86_64 usagetype: only ARM products carry a
# cpuArchitecture attribute, and the x86_64 usagetype is the same with "-ARM-" removed (all regions).
data "aws_pricing_product" "fargate_vcpu_hours" {
  count = local.pricing_enabled && var.fargate_vcpu_hours > 0 ? 1 : 0

  service_code = "AmazonECS"

  filters {
    field = "cpuArchitecture"
    value = "ARM"
  }

  filters {
    field = "cputype"
    value = "perCPU"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Fargate ARM64 memory GB hours (and the x86_64 usagetype, as above)
data "aws_pricing_product" "fargate_memory_gb_hours" {
  count = local.pricing_enabled && var.fargate_memory_gb_hours > 0 ? 1 : 0

  service_code = "AmazonECS"

  filters {
    field = "cpuArchitecture"
    value = "ARM"
  }

  filters {
    field = "memorytype"
    value = "perGB"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Fargate x86_64 (Linux) vCPU hours
data "aws_pricing_product" "fargate_x86_vcpu_hours" {
  count = local.pricing_enabled && var.fargate_vcpu_hours > 0 && var.fargate_cpu_architecture == "X86_64" ? 1 : 0

  service_code = "AmazonECS"

  filters {
    field = "usagetype"
    value = replace(jsondecode(data.aws_pricing_product.fargate_vcpu_hours[0].result).product.attributes.usagetype, "-ARM-", "-")
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# Fargate x86_64 (Linux) memory GB hours
data "aws_pricing_product" "fargate_x86_memory_gb_hours" {
  count = local.pricing_enabled && var.fargate_memory_gb_hours > 0 && var.fargate_cpu_architecture == "X86_64" ? 1 : 0

  service_code = "AmazonECS"

  filters {
    field = "usagetype"
    value = replace(jsondecode(data.aws_pricing_product.fargate_memory_gb_hours[0].result).product.attributes.usagetype, "-ARM-", "-")
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# CloudWatch custom metrics (metric-month, tiered; the first paid tier is used)
data "aws_pricing_product" "cloudwatch_custom_metrics" {
  count = local.pricing_enabled && var.cloudwatch_custom_metric_count > 0 ? 1 : 0

  service_code = "AmazonCloudWatch"

  filters {
    field = "group"
    value = "Metric"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# S3 Tables storage (GB-month)
data "aws_pricing_product" "s3tables_storage" {
  count = local.pricing_enabled && var.s3tables_storage_gb > 0 ? 1 : 0

  service_code = "AmazonS3"

  filters {
    field = "volumeType"
    value = "Tables"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# S3 Standard storage (GB-month); the filters return one product in every region
data "aws_pricing_product" "s3_storage" {
  count = local.pricing_enabled && var.s3_storage_gb > 0 ? 1 : 0

  service_code = "AmazonS3"

  filters {
    field = "productFamily"
    value = "Storage"
  }

  filters {
    field = "volumeType"
    value = "Standard"
  }

  filters {
    field = "storageClass"
    value = "General Purpose"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}

# ECR private repository storage (GB-month)
data "aws_pricing_product" "ecr_storage" {
  count = local.pricing_enabled && var.ecr_storage_gb > 0 ? 1 : 0

  service_code = "AmazonECR"

  filters {
    field = "storageType"
    value = "S3"
  }

  filters {
    field = "regionCode"
    value = var.region
  }
}
