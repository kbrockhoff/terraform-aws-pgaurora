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
