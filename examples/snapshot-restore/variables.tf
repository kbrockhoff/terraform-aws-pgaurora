variable "name_prefix" {
  description = "Organization unique prefix to use for resource names. The source cluster appends -src, so at most 20 characters."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,18}[a-z0-9]$", var.name_prefix))
    error_message = "The name_prefix value must be between 2 and 20 characters."
  }
}

variable "snapshot_identifier" {
  description = "ID or ARN of an existing Aurora PostgreSQL cluster snapshot to restore. Null creates a source cluster and snapshots it."
  type        = string
  default     = null
}

variable "engine_version" {
  description = "PostgreSQL major version of the source and restored clusters. Must match the snapshot's major version."
  type        = string
  default     = "17"
}

variable "database_name" {
  description = "Database created in the source cluster, and the restored database the setup runs in"
  type        = string
  default     = "app"
}
