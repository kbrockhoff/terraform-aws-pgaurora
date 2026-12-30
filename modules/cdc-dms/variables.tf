# ----
# Common
# ----

variable "enabled" {
  description = "Set to false to prevent the module from creating any resources"
  type        = bool
  default     = true
}

variable "name_prefix" {
  description = "Organization unique prefix to use for resource names, usually the parent cluster's name_prefix"
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,22}[a-z0-9]$", var.name_prefix))
    error_message = "The name_prefix value must start with a lowercase letter, followed by 0 to 22 alphanumeric or hyphen characters, ending with alphanumeric, for a total length of 2 to 24 characters."
  }
}

variable "tags" {
  description = "Tags/labels to apply to all resources"
  type        = map(string)
  default     = {}
}

variable "data_tags" {
  description = "Additional tags for resources that hold change data"
  type        = map(string)
  default     = {}
}

variable "environment_type" {
  description = "Environment type for configuration defaults: None, Ephemeral, Development, Testing, UAT, Production, MissionCritical"
  type        = string
  default     = "Development"

  validation {
    condition     = contains(["None", "Ephemeral", "Development", "Testing", "UAT", "Production", "MissionCritical"], var.environment_type)
    error_message = "Environment type must be one of: None, Ephemeral, Development, Testing, UAT, Production, MissionCritical."
  }
}

# ----
# Source database and placement
# ----

variable "source_database" {
  description = <<-EOT
    The Aurora PostgreSQL cluster to capture from.
    - cluster_arn, master_secret_arn: used through the RDS Data API to drop the replication slot on destroy.
      The cluster must have the Data API enabled.
    - cluster_security_group_id: the cluster's security group; the pipeline is allowed to reach it on port.
    - secret_arn: Secrets Manager secret with username and password keys for a user that has the
      rds_replication role and SELECT on the captured tables (the root module's cdc_replicator).
    - database_name: database to capture.
    - heartbeat_schema: existing schema the user can create tables in, for the DMS WAL heartbeat. The
      module also records the slot DMS uses there, so destroy drops only that slot.
    - usernames: the users the secret can hold (alternating-users rotation); the slot whose connection
      uses one of them is the pipeline's.
  EOT
  type = object({
    cluster_arn               = string
    master_secret_arn         = string
    cluster_security_group_id = string
    secret_arn                = string
    database_name             = string
    port                      = optional(number, 5432)
    heartbeat_schema          = optional(string, "dms_cdc")
    usernames                 = optional(list(string), ["cdc_replicator", "cdc_replicator_clone"])
  })
}

variable "networktags_name" {
  description = "Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable'"
  type        = string
  default     = "NetworkTags"
  nullable    = false
}

variable "network" {
  description = "VPC and private subnets the replication instance runs in. Defaults: the VPC tagged <networktags_name> = standard and its subnets tagged nonroutable; vpc_id and subnet_ids override them. The module creates no VPC endpoints: the subnets must reach Secrets Manager and Kinesis through the VPC's own endpoints or NAT."
  type = object({
    vpc_id     = optional(string, "")
    subnet_ids = optional(list(string), [])
  })
  default  = {}
  nullable = false
}

variable "cluster_ingress" {
  description = "Add the PostgreSQL ingress rule from the pipeline to the cluster security group. The root module adds its own rule, so it sets this to false; set true when using this module standalone."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "ARN of the customer managed KMS key for the stream, the DLQ, the logs, the table and DMS storage"
  type        = string
}

# ----
# What to capture and where to write it
# ----

variable "table_bucket_arn" {
  description = "ARN of the S3 table bucket the raw table is written to"
  type        = string
}

variable "table_writer_role_arn" {
  description = <<-EOT
    ARN of the externally managed IAM role Data Firehose uses to write the raw table. Its trust policy must
    allow firehose.amazonaws.com; Lake Formation grants on the table, when Lake Formation governs the
    account's S3 Tables integration, are managed outside this module. The module attaches the delivery
    policy (stream read, transform invoke, table write, dead-letter bucket, logs, KMS) to it.
  EOT
  type        = string
}

variable "tables" {
  description = "Tables to capture: whole schemas, schema.table entries, or all = true for every table in the database"
  type = object({
    schemas = optional(list(string), ["public"])
    tables  = optional(list(string), [])
    all     = optional(bool, false)
  })
  default = {}

  validation {
    condition = alltrue(concat(
      [for s in var.tables.schemas : can(regex("^[a-z_][a-z0-9_]{0,62}$", s))],
      [for t in var.tables.tables : can(regex("^[a-z_][a-z0-9_]{0,62}\\.[a-z_][a-z0-9_]{0,62}$", t))],
    ))
    error_message = "tables.schemas entries must be lowercase identifiers, and tables entries schema.table."
  }
}

variable "delivery" {
  description = <<-EOT
    Raw table and stream settings. Null values take the environment defaults.
  EOT
  type = object({
    namespace                 = optional(string)
    table_name                = optional(string, "cdc_raw_dms")
    data_freshness_seconds    = optional(number, 300)
    stream_retention_hours    = optional(number)
    subscriber_principal_arns = optional(list(string), [])
    remove_table_on_destroy   = optional(bool, false)
  })
  default = {}
}

variable "replication" {
  description = <<-EOT
    DMS settings. Null values take the environment defaults.
    - instance_class, multi_az, allocated_storage, engine_version: the replication instance.
    - initial_snapshot: full-load-and-cdc (true) or cdc only (false).
    - before_image_columns: before image contents, pk-only, non-lob or all.
    - create_dms_service_roles: create the account-level dms-vpc-role and dms-cloudwatch-logs-role.
      Set false when they already exist in the account.
    - ca_certificate_pem: CA bundle for verify-full TLS. Null uses the RDS global bundle shipped with the module.
  EOT
  type = object({
    instance_class           = optional(string)
    multi_az                 = optional(bool)
    allocated_storage        = optional(number)
    engine_version           = optional(string, "3.6.1")
    initial_snapshot         = optional(bool, true)
    before_image_columns     = optional(string, "pk-only")
    create_dms_service_roles = optional(bool, true)
    ca_certificate_pem       = optional(string)
  })
  default = {}

  validation {
    condition     = contains(["pk-only", "non-lob", "all"], var.replication.before_image_columns)
    error_message = "replication.before_image_columns must be pk-only, non-lob or all."
  }
}

# ----
# Operations
# ----

variable "alarms" {
  description = "Pipeline alarms. enabled = null takes the environment default (on for Production and MissionCritical)."
  type = object({
    enabled                   = optional(bool)
    sns_topic_arn             = optional(string, "")
    latency_threshold_seconds = optional(number, 300)
  })
  default = {}
}

variable "log_retention_days" {
  description = "Retention of the pipeline's CloudWatch log groups"
  type        = number
  default     = 30
}

variable "source_ready" {
  description = "Opaque value the root module sets from the setup SQL and the replication secret's rotation. The producer starts only after it is known, so the database objects and a valid credential exist first."
  type        = string
  default     = ""
}
