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
    - cluster_arn, master_secret_arn: used through the RDS Data API to drop the replication slot and
      offsets table on destroy. The cluster must have the Data API enabled.
    - writer_endpoint, port, database_name: where Debezium connects. Use the cluster (writer) endpoint.
    - cluster_security_group_id: the cluster's security group.
    - secret_arn: Secrets Manager secret with username and password keys for a user that has the
      rds_replication role, SELECT on the captured tables, and owns offsets_schema.
    - publication_name: existing publication covering the captured tables.
    - offsets_schema: existing schema where Debezium keeps its offsets table. It is excluded from capture.
  EOT
  type = object({
    cluster_arn               = string
    master_secret_arn         = string
    writer_endpoint           = string
    port                      = optional(number, 5432)
    database_name             = string
    cluster_security_group_id = string
    secret_arn                = string
    publication_name          = string
    offsets_schema            = optional(string, "debezium_cdc")
  })
}

variable "networktags_name" {
  description = "Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable'"
  type        = string
  default     = "NetworkTags"
  nullable    = false
}

variable "network" {
  description = <<-EOT
    VPC and private subnets the Debezium task runs in (2 or more Availability Zones for UAT and above).
    Defaults: the VPC tagged <networktags_name> = "standard" and its subnets tagged "nonroutable";
    vpc_id and subnet_ids override them (explicit subnets also set the VPC).
    The module creates no VPC endpoints: the subnets must reach Secrets Manager, Kinesis, CloudWatch Logs,
    ECR and S3 (image layers) through the VPC's own endpoints or NAT.
  EOT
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
  description = "ARN of the customer managed KMS key for the stream, the DLQ, the logs, the table and cached images"
  type        = string
}

# ----
# Where to write
# ----

variable "table_bucket_arn" {
  description = "ARN of the S3 table bucket the raw table is written to"
  type        = string
}

variable "table_writer_role_arn" {
  description = <<-EOT
    ARN of the externally managed IAM role the Kinesis channel uses to write the raw table. Its trust policy
    must allow kinesis.amazonaws.com; Lake Formation grants on the table, when Lake Formation governs the
    account's S3 Tables integration, are managed outside this module. The module attaches the delivery
    policy (stream read, table write, schema read, dead-letter bucket, logs, KMS) to it.
  EOT
  type        = string
}

variable "tables" {
  description = "Tables to capture, matching the root module's publication, so the initial snapshot reads only these: whole schemas, schema.table entries, or all = true for every table in the database"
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
  description = "Raw table and stream settings. Null values take the environment defaults."
  type = object({
    namespace                 = optional(string)
    table_name                = optional(string, "cdc_raw_debezium")
    data_freshness_seconds    = optional(number, 300)
    stream_retention_hours    = optional(number)
    subscriber_principal_arns = optional(list(string), [])
    remove_table_on_destroy   = optional(bool, false)
  })
  default = {}
}

# ----
# Debezium Server
# ----

variable "engine" {
  description = <<-EOT
    Debezium Server settings. Null values take the module-pinned image and the environment defaults.
    - image_tag, image_digest: quay.io/debezium/server version. Change both together.
    - cpu, memory: Fargate task size.
    - cpu_architecture: ARM64 or X86_64.
    - initial_snapshot: emit the existing rows (snapshot.mode initial) or start from now (no_data).
    - heartbeat_interval_ms: heartbeat that keeps the slot advancing on an idle database.
    - extra_properties: additional debezium.source.* properties, keyed without the prefix
      (for example "max.batch.size" = "4096"). Keys that the module manages are rejected.
  EOT
  type = object({
    image_tag             = optional(string)
    image_digest          = optional(string)
    cpu                   = optional(number)
    memory                = optional(number)
    cpu_architecture      = optional(string, "ARM64")
    initial_snapshot      = optional(bool, true)
    heartbeat_interval_ms = optional(number, 60000)
    extra_properties      = optional(map(string), {})
  })
  default = {}

  validation {
    condition     = contains(["ARM64", "X86_64"], var.engine.cpu_architecture)
    error_message = "engine.cpu_architecture must be ARM64 or X86_64."
  }

  validation {
    condition     = alltrue([for k in keys(var.engine.extra_properties) : can(regex("^[a-z0-9]+(\\.[a-z0-9]+)*$", k))])
    error_message = "engine.extra_properties keys must be dotted lowercase property names such as max.batch.size."
  }

  validation {
    condition = !anytrue([
      for k in keys(var.engine.extra_properties) : anytrue([
        for p in ["connector.", "database.", "offset.", "plugin.", "publication.", "slot.", "snapshot.mode", "topic.", "tombstones.", "schema.", "table.", "heartbeat.interval", "decimal."] : startswith(k, p)
      ])
    ])
    error_message = "engine.extra_properties cannot override settings the module manages (connection, credentials, offsets, slot, publication, snapshot mode, topics, schema and table filters, heartbeat interval, decimal handling)."
  }
}

variable "image" {
  description = "Image supply. create_pull_through_cache_rule adds an ECR pull-through cache rule for quay.io under repository_prefix (default <name_prefix>-quay). Set it false to use an existing rule, and give its prefix."
  type = object({
    create_pull_through_cache_rule = optional(bool, true)
    repository_prefix              = optional(string)
  })
  default = {}

  validation {
    condition     = var.image.create_pull_through_cache_rule || var.image.repository_prefix != null
    error_message = "image.repository_prefix is required when create_pull_through_cache_rule is false."
  }
}

variable "redeploy_schedule" {
  description = "EventBridge Scheduler expression for the forced redeploy that picks up the rotated credential"
  type        = string
  default     = "rate(7 days)"

  validation {
    condition     = can(regex("^(rate|cron)\\(", var.redeploy_schedule))
    error_message = "redeploy_schedule must be a rate() or cron() expression."
  }
}

# ----
# Operations
# ----

variable "alarms" {
  description = "Pipeline alarms. enabled = null takes the environment default (on for Production and MissionCritical)."
  type = object({
    enabled       = optional(bool)
    sns_topic_arn = optional(string, "")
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
