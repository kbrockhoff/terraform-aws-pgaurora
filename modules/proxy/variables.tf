variable "enabled" {
  description = "Set to false to prevent the module from creating any resources"
  type        = bool
  default     = true
}

variable "name_prefix" {
  description = "Organization unique prefix to use for resource names. Usually the parent cluster's name_prefix."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,22}[a-z0-9]$", var.name_prefix))
    error_message = "The name_prefix value must start with a lowercase letter, followed by 0 to 22 alphanumeric or hyphen characters, ending with alphanumeric, for a total length of 2 to 24 characters."
  }
}

variable "cluster_id" {
  description = "Identifier of the Aurora PostgreSQL cluster to front"
  type        = string
}

variable "cluster_resource_id" {
  description = "Resource ID of the cluster (cluster-XXXX), used to scope rds-db:connect"
  type        = string
}

variable "cluster_security_group_id" {
  description = "Security group of the cluster. The module adds an ingress rule to it for the proxy."
  type        = string
}

variable "networktags_name" {
  description = "Name of the network tags key: the VPC is found by the value 'standard', subnets by 'database'"
  type        = string
  default     = "NetworkTags"
  nullable    = false
}

variable "subnet_ids" {
  description = "Subnet IDs for the proxy. Empty uses the VPC's subnets tagged <networktags_name> = \"database\". They must reach the AWS APIs the module needs through VPC endpoints or NAT."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "vpc_id" {
  description = "VPC ID. Empty uses the VPC tagged <networktags_name> = \"standard\", or the VPC of subnet_ids when given."
  type        = string
  default     = ""
  nullable    = false
}

variable "db_port" {
  description = "Port the cluster and proxy listen on"
  type        = number
  default     = 5432
}

variable "kms_key_arn" {
  description = "ARN of the KMS key that encrypts the proxy log group"
  type        = string
}

variable "iam_user_names" {
  description = "Database users allowed through the proxy. All authenticate with IAM; password users connect directly to the cluster."
  type        = list(string)

  validation {
    condition     = length(var.iam_user_names) > 0 && alltrue([for n in var.iam_user_names : can(regex("^[a-z_][a-z0-9_]{0,62}$", n))])
    error_message = "iam_user_names must list at least one valid PostgreSQL user name."
  }
}

variable "reader_endpoint_enabled" {
  description = "Create a read-only proxy endpoint that routes to the cluster's readers. Enable only when the cluster has readers."
  type        = bool
  default     = false
}

variable "allowed_security_group_ids" {
  description = "Security groups admitted to the proxy on the database port"
  type        = list(string)
  default     = []
}

variable "allowed_cidr_blocks" {
  description = "IPv4 CIDR blocks admitted to the proxy on the database port"
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.allowed_cidr_blocks : can(cidrhost(c, 0))])
    error_message = "Every allowed_cidr_blocks entry must be a valid IPv4 CIDR block."
  }
}

variable "log_retention_days" {
  description = "Retention of the proxy log group"
  type        = number
  default     = 30
}

variable "debug_logging" {
  description = "Log the SQL statements passing through the proxy. Leave off outside troubleshooting: statements can contain sensitive data."
  type        = bool
  default     = false
}

variable "pool_config" {
  description = "Connection pool settings for the proxy's default target group, plus the client idle timeout"
  type = object({
    idle_client_timeout          = optional(number, 1800)
    connection_borrow_timeout    = optional(number, 120)
    max_connections_percent      = optional(number, 80)
    max_idle_connections_percent = optional(number, 40)
    session_pinning_filters      = optional(list(string), [])
    init_query                   = optional(string)
  })
  default = {}

  validation {
    condition = (
      var.pool_config.max_connections_percent >= 1 && var.pool_config.max_connections_percent <= 100 &&
      var.pool_config.max_idle_connections_percent >= 0 &&
      var.pool_config.max_idle_connections_percent <= var.pool_config.max_connections_percent
    )
    error_message = "max_connections_percent must be 1-100, and max_idle_connections_percent between 0 and max_connections_percent."
  }

  validation {
    condition     = length(var.pool_config.session_pinning_filters) == 0
    error_message = "session_pinning_filters is not supported for PostgreSQL proxies; leave it empty."
  }
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}
