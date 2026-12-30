# Internal submodule: called only by modules/cdc-dms and modules/cdc-debezium. Not a public interface.

variable "enabled" {
  description = "Set to false to prevent the module from creating any resources"
  type        = bool
  default     = true
}

variable "name_prefix" {
  description = "Prefix for resource names, usually the parent cluster's name_prefix"
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,22}[a-z0-9]$", var.name_prefix))
    error_message = "The name_prefix value must start with a lowercase letter, followed by 0 to 22 alphanumeric or hyphen characters, ending with alphanumeric, for a total length of 2 to 24 characters."
  }
}

variable "pipeline" {
  description = "Name of the change producer (dms or debezium), used in resource names"
  type        = string

  validation {
    condition     = contains(["dms", "debezium"], var.pipeline)
    error_message = "pipeline must be dms or debezium."
  }
}

variable "tags" {
  description = "Tags applied to every resource"
  type        = map(string)
  default     = {}
}

variable "data_tags" {
  description = "Additional tags for resources that hold change data (stream, DLQ bucket)"
  type        = map(string)
  default     = {}
}

variable "kms_key_arn" {
  description = "ARN of the customer managed KMS key encrypting the stream, the DLQ, the logs and the delivered table"
  type        = string
}

variable "table_bucket_arn" {
  description = "ARN of the S3 table bucket the raw table is written to"
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:s3tables:[a-z0-9-]+:[0-9]{12}:bucket/[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.table_bucket_arn))
    error_message = "table_bucket_arn must be an S3 table bucket ARN."
  }
}

variable "table_writer_role_arn" {
  description = <<-EOT
    ARN of the IAM role that writes the raw table: the Kinesis channel's service execution role (channel)
    or the Data Firehose role (firehose). It is created outside this module, together with its trust policy
    (kinesis.amazonaws.com for channel, firehose.amazonaws.com for firehose) and any Lake Formation grants
    on the table. The module attaches an inline policy named <name_prefix>-cdc-<pipeline>-delivery with the
    access delivery needs: stream read, table write, the dead-letter bucket, logs and the KMS key.
  EOT
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/[\\w+=,.@/-]+$", var.table_writer_role_arn))
    error_message = "table_writer_role_arn must be an IAM role ARN (arn:aws:iam::<account>:role/<name>)."
  }
}

variable "namespace" {
  description = "Namespace in the table bucket. Created if it does not exist and left in place on destroy unless remove_table_on_destroy is true and it is empty."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9_]{1,255}$", var.namespace))
    error_message = "namespace must contain only lowercase letters, digits and underscores."
  }
}

variable "table_name" {
  description = "Name of the raw streaming table. The channel creates it on first delivery."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9_]{1,255}$", var.table_name))
    error_message = "table_name must contain only lowercase letters, digits and underscores."
  }
}

variable "delivery_method" {
  description = "How records reach the table: channel (Kinesis channel to a streaming table) or firehose (Lambda transform and Data Firehose)"
  type        = string
  default     = "channel"

  validation {
    condition     = contains(["channel", "firehose"], var.delivery_method)
    error_message = "delivery_method must be channel or firehose."
  }
}

variable "schema_definition" {
  description = "channel only: JSON Schema document the channel validates records against. Fields it does not declare are dropped."
  type        = string
  default     = null

  validation {
    condition     = var.delivery_method != "channel" || var.schema_definition != null
    error_message = "schema_definition is required for the channel delivery method."
  }
}

variable "partition_source_column" {
  description = "channel only: top-level date-time column the table is partitioned on by hour (TIME_HOUR). The channel rejects nested fields."
  type        = string
  default     = null

  validation {
    condition     = var.delivery_method != "channel" || can(regex("^[a-zA-Z0-9_]{1,255}$", var.partition_source_column))
    error_message = "partition_source_column is required for the channel delivery method and must be a top-level field (^[a-zA-Z0-9_]+$)."
  }
}

variable "firehose" {
  description = <<-EOT
    firehose only:
    - table_metadata_json: S3 Tables CreateTable metadata ({"iceberg": {"schemaV2": ..., "partitionSpec": ...}}).
      The module creates the table with it; Firehose writes rows whose JSON keys match its columns.
    - transform_source_path: Python file with handler(event, context), the Firehose record transform that
      turns each stream record into one such row.
  EOT
  type = object({
    table_metadata_json   = string
    transform_source_path = string
  })
  default = null

  validation {
    condition     = var.delivery_method != "firehose" || var.firehose != null
    error_message = "firehose is required for the firehose delivery method."
  }

  validation {
    condition     = var.firehose == null || can(jsondecode(var.firehose.table_metadata_json).iceberg)
    error_message = "firehose.table_metadata_json must be a JSON object with an iceberg key."
  }
}

variable "data_freshness_seconds" {
  description = "How long the channel buffers records before committing them to the table, 300 to 900"
  type        = number
  default     = 300

  validation {
    condition     = var.data_freshness_seconds >= 300 && var.data_freshness_seconds <= 900
    error_message = "data_freshness_seconds must be between 300 and 900."
  }
}

variable "stream_retention_hours" {
  description = "Retention of the Kinesis stream, 24 to 8760 hours"
  type        = number
  default     = 24

  validation {
    condition     = var.stream_retention_hours >= 24 && var.stream_retention_hours <= 8760
    error_message = "stream_retention_hours must be between 24 and 8760."
  }
}

variable "subscriber_principal_arns" {
  description = "IAM principals granted read access to the stream through its resource policy"
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  description = "Retention of the channel's CloudWatch log group"
  type        = number
  default     = 30
}

variable "remove_table_on_destroy" {
  description = "Delete the raw table (and the namespace, if it is then empty) when this module is destroyed"
  type        = bool
  default     = false
}

variable "alarms" {
  description = "Delivery alarms: enabled, the SNS topic to notify, and the freshness threshold in seconds"
  type = object({
    enabled                     = optional(bool, false)
    sns_topic_arn               = optional(string, "")
    freshness_threshold_seconds = optional(number, 900)
  })
  default = {}
}
