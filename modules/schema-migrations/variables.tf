# ----
# Common
# ----

variable "enabled" {
  description = "Set to false to prevent the module from creating any resources"
  type        = bool
  default     = true
}

variable "name_prefix" {
  description = "Organization unique prefix to use for resource names, usually the cluster's name_prefix"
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
  description = "Additional tags for resources that hold migration bundles, results and schema snapshots"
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

variable "instance_name" {
  description = "Name of this migration instance, unique per cluster. Resources are named <name_prefix>-<instance_name>-migrate."
  type        = string
  default     = "default"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,14}[a-z0-9]$", var.instance_name))
    error_message = "instance_name must start with a lowercase letter, contain only lowercase letters, digits and hyphens, end with a letter or digit, and be 2 to 16 characters long."
  }
}

# ----
# Target database and placement
# ----

variable "database" {
  description = <<-EOT
    The database this instance migrates, from the cluster module's outputs.
    - cluster_id: cluster_id output (names the log group).
    - writer_endpoint, port, database_name: where the runner connects.
    - security_group_id: the cluster's security group (security_group_id output).
    - migrator_username: the IAM-authenticated read-write app user declared in the cluster's
      users_config that owns the migrated objects.
    - migrator_connect_arn: app_user_connect_arns[migrator_username] from the cluster module.
  EOT
  type = object({
    cluster_id           = string
    writer_endpoint      = string
    port                 = optional(number, 5432)
    database_name        = string
    security_group_id    = string
    migrator_username    = optional(string, "schema_migrator")
    migrator_connect_arn = string
  })

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_]{0,56}$", var.database.migrator_username))
    error_message = "database.migrator_username must be a valid lowercase user name, as in the cluster's users_config."
  }

  validation {
    condition     = !var.enabled || can(regex("^arn:aws[a-z-]*:rds-db:[a-z0-9-]+:[0-9]{12}:dbuser:[^/]+/${var.database.migrator_username}$", var.database.migrator_connect_arn))
    error_message = "database.migrator_connect_arn must be an rds-db:connect ARN ending in /<migrator_username> (use the cluster module's app_user_connect_arns output)."
  }

  validation {
    condition     = var.database.port >= 1 && var.database.port <= 65535
    error_message = "database.port must be a valid TCP port."
  }
}

variable "networktags_name" {
  description = "Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable'"
  type        = string
  default     = "NetworkTags"
  nullable    = false
}

variable "network" {
  description = <<-EOT
    Where the runner task runs. By default the VPC tagged <networktags_name> = "standard" and its subnets
    tagged "nonroutable"; vpc_id and subnet_ids override them (explicit subnets also set the VPC).
    The module creates no VPC endpoints or NAT. The subnets must reach S3, ECR, CloudWatch Logs and STS on
    443. api_egress narrows that HTTPS egress: prefix_list_ids (for example the S3 gateway endpoint's
    managed prefix list) and cidr_blocks (for example the interface endpoint subnets). When both are
    empty, HTTPS egress is allowed to any destination.
  EOT
  type = object({
    vpc_id     = optional(string, "")
    subnet_ids = optional(list(string), [])
    api_egress = optional(object({
      prefix_list_ids = optional(list(string), [])
      cidr_blocks     = optional(list(string), [])
    }), {})
  })
  default  = {}
  nullable = false

  validation {
    condition     = alltrue([for p in var.network.api_egress.prefix_list_ids : can(regex("^pl-[0-9a-f]+$", p))])
    error_message = "network.api_egress.prefix_list_ids entries must be managed prefix list IDs (pl-...)."
  }

  validation {
    condition     = alltrue([for c in var.network.api_egress.cidr_blocks : can(cidrhost(c, 0)) && c != "0.0.0.0/0"])
    error_message = "network.api_egress.cidr_blocks entries must be valid IPv4 CIDR blocks other than 0.0.0.0/0 (leave both lists empty for open HTTPS egress)."
  }
}

variable "cluster_ingress" {
  description = "Add the PostgreSQL ingress rule from the runner security group to database.security_group_id"
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "ARN of the cluster's customer managed KMS key (kms_key_arn output), used for the bucket, logs and cached images"
  type        = string

  validation {
    condition     = !var.enabled || can(regex("^arn:aws[a-z-]*:kms:", var.kms_key_arn))
    error_message = "kms_key_arn must be a KMS key ARN."
  }
}

# ----
# Migrations
# ----

variable "history_schema" {
  description = "Schema that holds flyway_schema_history and migration_runs. It must be one of the migrator user's schemas in the cluster's users_config."
  type        = string
  default     = "schema_migrations"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_]{0,62}$", var.history_schema))
    error_message = "history_schema must be a lowercase identifier."
  }
}

variable "managed_schemas" {
  description = "Schemas the migrations manage. They are dumped for schema snapshots and drift checks."
  type        = list(string)
  default     = ["public"]

  validation {
    condition     = length(var.managed_schemas) > 0 && alltrue([for s in var.managed_schemas : can(regex("^[a-z_][a-z0-9_]{0,62}$", s))])
    error_message = "managed_schemas must list at least one schema, each a lowercase identifier."
  }
}

# ----
# Pipeline identity
# ----

variable "pipeline_identity" {
  description = <<-EOT
    The GitHub Actions identity that uploads bundles and starts runs.
    - create_role: create the IAM role. When false, attach pipeline_policy_json to an existing role.
    - oidc_provider_arn: the account's token.actions.githubusercontent.com OIDC provider.
    - subjects: allowed OIDC sub claims for this environment only, such as
      repo:<org>/<repo>:environment:production or repo:<org>/<repo>:pull_request.
    - workflow_refs: allowed job_workflow_ref claims. The default allows only released tags of this
      module's shared workflow. An empty list drops the condition (not recommended).
    - repository_ids: optional immutable repository IDs (repository_id claim).
    - max_session_duration: role session limit, at least run_timeout + 10 minutes (the workflow polls the
      task for the whole run).
  EOT
  type = object({
    create_role          = optional(bool, true)
    oidc_provider_arn    = optional(string)
    subjects             = optional(list(string), [])
    workflow_refs        = optional(list(string), ["kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@refs/tags/v*"])
    repository_ids       = optional(list(string), [])
    max_session_duration = optional(number, 7200)
  })

  validation {
    condition     = alltrue([for s in var.pipeline_identity.subjects : can(regex("^repo:[A-Za-z0-9_.-]+/[A-Za-z0-9_.*-]+:.+$", s))])
    error_message = "pipeline_identity.subjects entries must look like repo:<owner>/<repo>:<context>, with a literal owner (no wildcard)."
  }

  validation {
    condition     = !var.pipeline_identity.create_role || (var.pipeline_identity.oidc_provider_arn != null && length(var.pipeline_identity.subjects) > 0)
    error_message = "pipeline_identity.oidc_provider_arn and at least one subject are required when create_role is true."
  }

  validation {
    condition     = var.pipeline_identity.oidc_provider_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:oidc-provider/token\\.actions\\.githubusercontent\\.com$", coalesce(var.pipeline_identity.oidc_provider_arn, "x")))
    error_message = "pipeline_identity.oidc_provider_arn must be the GitHub Actions OIDC provider ARN (…:oidc-provider/token.actions.githubusercontent.com)."
  }

  validation {
    condition     = alltrue([for r in var.pipeline_identity.repository_ids : can(regex("^[0-9]+$", r))])
    error_message = "pipeline_identity.repository_ids entries must be numeric GitHub repository IDs."
  }

  validation {
    condition     = var.pipeline_identity.max_session_duration >= 3600 && var.pipeline_identity.max_session_duration <= 43200
    error_message = "pipeline_identity.max_session_duration must be between 3600 and 43200 seconds."
  }
}

# ----
# Runner
# ----

variable "runner" {
  description = <<-EOT
    Runner task settings.
    - image_uri: a full image URI pinned by digest (for a mirror). Null runs the module's pinned image
      through the pull-through cache.
    - cpu, memory: Fargate task size.
    - cpu_architecture: ARM64 or X86_64.
    - ecs_cluster_arn: an existing ECS cluster. Null creates one.
    - create_pull_through_cache_rule: create the ECR pull-through cache rule for public.ecr.aws under
      repository_prefix (default <name_prefix>-mig-<instance_name>, cut to 30 characters). Set false to
      reuse an existing public.ecr.aws rule, and give its prefix.
  EOT
  type = object({
    image_uri                      = optional(string)
    cpu                            = optional(number, 512)
    memory                         = optional(number, 1024)
    cpu_architecture               = optional(string, "ARM64")
    ecs_cluster_arn                = optional(string)
    create_pull_through_cache_rule = optional(bool, true)
    repository_prefix              = optional(string)
  })
  default = {}

  validation {
    condition     = contains(["ARM64", "X86_64"], var.runner.cpu_architecture)
    error_message = "runner.cpu_architecture must be ARM64 or X86_64."
  }

  validation {
    condition = contains([
      "256/512", "256/1024", "256/2048",
      "512/1024", "512/2048", "512/3072", "512/4096",
      "1024/2048", "1024/3072", "1024/4096", "1024/5120", "1024/6144", "1024/7168", "1024/8192",
      "2048/4096", "2048/5120", "2048/6144", "2048/7168", "2048/8192",
      "4096/8192",
    ], "${var.runner.cpu}/${var.runner.memory}")
    error_message = "runner.cpu/runner.memory must be a valid Fargate combination up to 4096 CPU units and 8192 MiB."
  }

  validation {
    condition     = var.runner.image_uri == null || can(regex("@sha256:[0-9a-f]{64}$", coalesce(var.runner.image_uri, "x")))
    error_message = "runner.image_uri must be pinned by digest (…@sha256:<64 hex>)."
  }

  validation {
    condition     = var.runner.repository_prefix == null || can(regex("^[a-z0-9][a-z0-9._/-]{0,28}[a-z0-9]$", coalesce(var.runner.repository_prefix, "aa")))
    error_message = "runner.repository_prefix must be 2 to 30 lowercase characters (ECR pull-through cache prefix)."
  }

  validation {
    condition     = var.runner.create_pull_through_cache_rule || var.runner.repository_prefix != null || var.runner.image_uri != null
    error_message = "runner.repository_prefix is required when create_pull_through_cache_rule is false and no image_uri is given."
  }
}

variable "execution" {
  description = <<-EOT
    Run behavior. Null values take the environment defaults.
    - lock_timeout, statement_timeout: PostgreSQL session limits for every migration (e.g. "5s", "15min").
    - queue_timeout: how long a run waits for another run on the same database.
    - run_timeout: limit for a whole run.
    - allow_validate: allow the validate mode (off by default for Production and MissionCritical).
    - destructive_gate: refuse destructive statements without an allow marker (on for UAT and above).
    - out_of_order: allow applying versions lower than the latest applied one.
    - baseline_version: adopt an existing database at this version on the first run.
  EOT
  type = object({
    lock_timeout      = optional(string)
    statement_timeout = optional(string)
    queue_timeout     = optional(string)
    run_timeout       = optional(string)
    allow_validate    = optional(bool)
    destructive_gate  = optional(bool)
    out_of_order      = optional(bool, false)
    baseline_version  = optional(string)
  })
  default = {}

  validation {
    condition = alltrue([
      for d in [var.execution.lock_timeout, var.execution.statement_timeout, var.execution.queue_timeout, var.execution.run_timeout] :
      d == null || can(regex("^[0-9]+(ms|s|min|h)$", coalesce(d, "0s")))
    ])
    error_message = "execution durations must be a number followed by ms, s, min or h, for example 5s or 15min."
  }

  validation {
    condition     = var.execution.baseline_version == null || can(regex("^[0-9]+(\\.[0-9]+)*$", coalesce(var.execution.baseline_version, "1")))
    error_message = "execution.baseline_version must be a version such as 1 or 2.1."
  }
}

# ----
# Operations
# ----

variable "retention" {
  description = <<-EOT
    Retention. Null values take the environment defaults.
    - log_days: run log retention.
    - bundle_days: retention of bundles and run results.
    - extended: use 365-day log retention in Enhanced environment types. Set it when the cluster's
      compliance_config asks for extended log retention.
  EOT
  type = object({
    log_days    = optional(number)
    bundle_days = optional(number)
    extended    = optional(bool, false)
  })
  default = {}

  validation {
    condition     = var.retention.log_days == null || contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], coalesce(var.retention.log_days, 1))
    error_message = "retention.log_days must be a CloudWatch Logs retention value (1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288 or 3653)."
  }

  validation {
    condition     = var.retention.bundle_days == null || (coalesce(var.retention.bundle_days, 1) >= 1 && coalesce(var.retention.bundle_days, 1) <= 3650)
    error_message = "retention.bundle_days must be between 1 and 3650."
  }
}

variable "alarms" {
  description = "Failure alarm. enabled = null takes the environment default (on for Production and MissionCritical). sns_topic_arn is the cluster's alarm_topic_arn output."
  type = object({
    enabled       = optional(bool)
    sns_topic_arn = optional(string, "")
  })
  default = {}
}

variable "drift_check" {
  description = "Optional scheduled drift check: an EventBridge Scheduler rate() or cron() expression, or null for none"
  type = object({
    schedule = optional(string)
  })
  default = {}

  validation {
    condition     = var.drift_check.schedule == null || can(regex("^(rate|cron)\\(", coalesce(var.drift_check.schedule, "x")))
    error_message = "drift_check.schedule must be a rate() or cron() expression."
  }
}

variable "artifact_bucket" {
  description = "Artifact bucket settings. name = null uses <name_prefix>-<instance_name>-migrate-<account>-<region>. force_destroy = null takes the environment default (true in Baseline types)."
  type = object({
    name          = optional(string)
    force_destroy = optional(bool)
  })
  default = {}

  validation {
    condition     = var.artifact_bucket.name == null || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", coalesce(var.artifact_bucket.name, "aaa")))
    error_message = "artifact_bucket.name must be a valid S3 bucket name."
  }
}

variable "cost_assumptions" {
  description = "Cost estimate settings: enabled (calls the Pricing API through the aws.pricing provider), runs per month and minutes per run"
  type = object({
    enabled         = optional(bool, true)
    runs_per_month  = optional(number, 30)
    minutes_per_run = optional(number, 10)
  })
  default = {}

  validation {
    condition     = var.cost_assumptions.runs_per_month >= 0 && var.cost_assumptions.minutes_per_run >= 0
    error_message = "cost_assumptions values must be zero or more."
  }
}
