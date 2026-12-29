variable "enabled" {
  description = "Set to false to prevent the module from creating any resources"
  type        = bool
  default     = true
}

variable "region" {
  description = "AWS region where the parent module deploys its resources, e.g. us-west-2"
  type        = string
}

# ----
# Product selectors
# ----

variable "aurora_compute_model" {
  description = "Compute model of the cluster, serverless or provisioned. Selects RDS Proxy pricing per ACU or per vCPU."
  type        = string
  default     = "provisioned"

  validation {
    condition     = contains(["serverless", "provisioned"], var.aurora_compute_model)
    error_message = "aurora_compute_model must be \"serverless\" or \"provisioned\"."
  }
}

variable "aurora_io_optimized" {
  description = "Price the cluster with the Aurora I/O-Optimized storage configuration instead of Aurora Standard"
  type        = bool
  default     = false
}

variable "aurora_instance_class" {
  description = "Provisioned instance class to price, e.g. db.r8g.large. Used only when aurora_instance_hours is above zero."
  type        = string
  default     = "db.r8g.large"

  validation {
    condition     = can(regex("^db\\.[a-z0-9-]+\\.[a-z0-9]+$", var.aurora_instance_class))
    error_message = "aurora_instance_class must be an RDS instance class such as db.r8g.large."
  }
}

# ----
# Quantities per month
# ----

variable "aurora_instance_hours" {
  description = "Provisioned instance hours per month across all instances, e.g. 730 per always-on instance"
  type        = number
  default     = 0

  validation {
    condition     = var.aurora_instance_hours >= 0
    error_message = "aurora_instance_hours must be zero or positive."
  }
}

variable "aurora_serverless_acu_hours" {
  description = "Serverless v2 ACU-hours per month across all instances"
  type        = number
  default     = 0

  validation {
    condition     = var.aurora_serverless_acu_hours >= 0
    error_message = "aurora_serverless_acu_hours must be zero or positive."
  }
}

variable "aurora_storage_gb" {
  description = "Average cluster storage in GB"
  type        = number
  default     = 0

  validation {
    condition     = var.aurora_storage_gb >= 0
    error_message = "aurora_storage_gb must be zero or positive."
  }
}

variable "aurora_io_requests" {
  description = "Storage I/O requests per month. Ignored when aurora_io_optimized is true."
  type        = number
  default     = 0

  validation {
    condition     = var.aurora_io_requests >= 0
    error_message = "aurora_io_requests must be zero or positive."
  }
}

variable "aurora_backup_storage_gb" {
  description = "Backup storage in GB beyond the free allowance (100% of cluster storage)"
  type        = number
  default     = 0

  validation {
    condition     = var.aurora_backup_storage_gb >= 0
    error_message = "aurora_backup_storage_gb must be zero or positive."
  }
}

variable "rds_proxy_monthly_hours" {
  description = "Hours per month an RDS Proxy fronts the cluster, e.g. 730, or 0 for no proxy"
  type        = number
  default     = 0

  validation {
    condition     = var.rds_proxy_monthly_hours >= 0 && var.rds_proxy_monthly_hours <= 744
    error_message = "rds_proxy_monthly_hours must be between 0 and 744."
  }
}

variable "secretsmanager_secret_count" {
  description = "Number of Secrets Manager secrets"
  type        = number
  default     = 0

  validation {
    condition     = var.secretsmanager_secret_count >= 0
    error_message = "secretsmanager_secret_count must be zero or positive."
  }
}

variable "lambda_requests" {
  description = "Lambda invocations per month"
  type        = number
  default     = 0

  validation {
    condition     = var.lambda_requests >= 0
    error_message = "lambda_requests must be zero or positive."
  }
}

variable "lambda_duration_gb_seconds" {
  description = "Lambda duration per month in GB-seconds (memory in GB times seconds)"
  type        = number
  default     = 0

  validation {
    condition     = var.lambda_duration_gb_seconds >= 0
    error_message = "lambda_duration_gb_seconds must be zero or positive."
  }
}

variable "kms_key_count" {
  description = "Number of KMS keys"
  type        = number
  default     = 0

  validation {
    condition     = var.kms_key_count >= 0
    error_message = "kms_key_count must be zero or positive."
  }
}

variable "cloudwatch_log_ingestion_gb" {
  description = "CloudWatch Logs ingestion per month in GB"
  type        = number
  default     = 0

  validation {
    condition     = var.cloudwatch_log_ingestion_gb >= 0
    error_message = "cloudwatch_log_ingestion_gb must be zero or positive."
  }
}

variable "cloudwatch_alarm_count" {
  description = "Number of standard resolution CloudWatch alarm metrics; an anomaly detection alarm counts as 3"
  type        = number
  default     = 0

  validation {
    condition     = var.cloudwatch_alarm_count >= 0
    error_message = "cloudwatch_alarm_count must be zero or positive."
  }
}

variable "sns_requests" {
  description = "SNS publish requests per month"
  type        = number
  default     = 0

  validation {
    condition     = var.sns_requests >= 0
    error_message = "sns_requests must be zero or positive."
  }
}

variable "aurora_serverless_floor_acu_hours" {
  description = "Serverless v2 ACU-hours a CDC-enabled writer runs at its 0.5 ACU floor instead of pausing"
  type        = number
  default     = 0

  validation {
    condition     = var.aurora_serverless_floor_acu_hours >= 0
    error_message = "aurora_serverless_floor_acu_hours must be zero or positive."
  }
}

variable "dms_instance_class" {
  description = "DMS replication instance class, e.g. dms.t3.small"
  type        = string
  default     = "dms.t3.small"

  validation {
    condition     = can(regex("^dms\\.[a-z0-9]+\\.[a-z0-9]+$", var.dms_instance_class))
    error_message = "dms_instance_class must look like dms.<family>.<size>."
  }
}

variable "dms_multi_az" {
  description = "Price the DMS replication instance and its storage as Multi-AZ"
  type        = bool
  default     = false
}

variable "dms_instance_hours" {
  description = "DMS replication instance hours per month"
  type        = number
  default     = 0

  validation {
    condition     = var.dms_instance_hours >= 0
    error_message = "dms_instance_hours must be zero or positive."
  }
}

variable "dms_storage_gb" {
  description = "DMS replication instance allocated storage in GB"
  type        = number
  default     = 0

  validation {
    condition     = var.dms_storage_gb >= 0
    error_message = "dms_storage_gb must be zero or positive."
  }
}

variable "kinesis_stream_hours" {
  description = "On-demand Kinesis stream hours per month"
  type        = number
  default     = 0

  validation {
    condition     = var.kinesis_stream_hours >= 0
    error_message = "kinesis_stream_hours must be zero or positive."
  }
}

variable "kinesis_ingest_gb" {
  description = "GB written to on-demand Kinesis streams per month"
  type        = number
  default     = 0

  validation {
    condition     = var.kinesis_ingest_gb >= 0
    error_message = "kinesis_ingest_gb must be zero or positive."
  }
}

variable "kinesis_extended_retention_gb_months" {
  description = "GB-months of on-demand stream data held beyond the included 24 hours (up to 7 days)"
  type        = number
  default     = 0

  validation {
    condition     = var.kinesis_extended_retention_gb_months >= 0
    error_message = "kinesis_extended_retention_gb_months must be zero or positive."
  }
}

variable "kinesis_channel_processed_gb" {
  description = "GB processed per month by a Kinesis channel delivering to S3 Tables"
  type        = number
  default     = 0

  validation {
    condition     = var.kinesis_channel_processed_gb >= 0
    error_message = "kinesis_channel_processed_gb must be zero or positive."
  }
}

variable "firehose_iceberg_ingest_gb" {
  description = "GB per month Data Firehose reads from a Kinesis stream and delivers to Apache Iceberg tables"
  type        = number
  default     = 0

  validation {
    condition     = var.firehose_iceberg_ingest_gb >= 0
    error_message = "firehose_iceberg_ingest_gb must be zero or positive."
  }
}

variable "fargate_vcpu_hours" {
  description = "Fargate vCPU-hours per month (architecture: fargate_cpu_architecture)"
  type        = number
  default     = 0

  validation {
    condition     = var.fargate_vcpu_hours >= 0
    error_message = "fargate_vcpu_hours must be zero or positive."
  }
}

variable "fargate_memory_gb_hours" {
  description = "Fargate memory GB-hours per month (architecture: fargate_cpu_architecture)"
  type        = number
  default     = 0

  validation {
    condition     = var.fargate_memory_gb_hours >= 0
    error_message = "fargate_memory_gb_hours must be zero or positive."
  }
}

variable "fargate_cpu_architecture" {
  description = "CPU architecture of the Fargate hours: ARM64 or X86_64 (Linux)"
  type        = string
  default     = "ARM64"

  validation {
    condition     = contains(["ARM64", "X86_64"], var.fargate_cpu_architecture)
    error_message = "fargate_cpu_architecture must be ARM64 or X86_64."
  }
}

variable "cloudwatch_custom_metric_count" {
  description = "CloudWatch custom metrics published in the month (each metric name and dimension set counts once)"
  type        = number
  default     = 0

  validation {
    condition     = var.cloudwatch_custom_metric_count >= 0
    error_message = "cloudwatch_custom_metric_count must be zero or positive."
  }
}

variable "s3tables_storage_gb" {
  description = "GB stored in S3 Tables"
  type        = number
  default     = 0

  validation {
    condition     = var.s3tables_storage_gb >= 0
    error_message = "s3tables_storage_gb must be zero or positive."
  }
}

variable "s3_storage_gb" {
  description = "GB stored in S3 Standard (for example schema migration bundles, results and snapshots)"
  type        = number
  default     = 0

  validation {
    condition     = var.s3_storage_gb >= 0
    error_message = "s3_storage_gb must be zero or positive."
  }
}

variable "ecr_storage_gb" {
  description = "GB stored in private ECR repositories (for example cached runner images)"
  type        = number
  default     = 0

  validation {
    condition     = var.ecr_storage_gb >= 0
    error_message = "ecr_storage_gb must be zero or positive."
  }
}

variable "scheduler_invocations" {
  description = "EventBridge Scheduler invocations per month, priced at the list rate beyond the account-wide free tier"
  type        = number
  default     = 0

  validation {
    condition     = var.scheduler_invocations >= 0
    error_message = "scheduler_invocations must be zero or positive."
  }
}
