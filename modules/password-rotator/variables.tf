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

variable "subnet_ids" {
  description = "Private subnet IDs the rotation function runs in, normally the cluster's database subnets"
  type        = list(string)
}

variable "vpc_id" {
  description = "ID of the VPC containing the subnets"
  type        = string
}

variable "vpc_cidr_block" {
  description = "CIDR block of the VPC, used as the default Secrets Manager egress destination"
  type        = string
}

variable "cluster_security_group_id" {
  description = "Security group of the Aurora cluster. The function may reach only this group on the database port."
  type        = string
}

variable "db_port" {
  description = "Port the cluster listens on"
  type        = number
  default     = 5432
}

variable "master_secret_arn" {
  description = "ARN of the cluster's master user secret, used by the alternating-users strategy to manage users"
  type        = string
}

variable "kms_key_arn" {
  description = "ARN of the KMS key that encrypts the master secret, the rotated secrets and the function's log group"
  type        = string
}

variable "secretsmanager_egress_cidr_blocks" {
  description = "Where the function reaches the Secrets Manager API on port 443. Null uses vpc_cidr_block, for a Secrets Manager interface endpoint (list every VPC CIDR when the endpoint sits in a secondary CIDR); set [\"0.0.0.0/0\"] when routing through NAT."
  type        = list(string)
  default     = null
}

variable "log_retention_days" {
  description = "Retention of the rotation function's log group"
  type        = number
  default     = 30
}

variable "application_version" {
  description = "Semantic version of the SecretsManagerRDSPostgreSQLRotationMultiUser application to deploy. Null deploys the latest published version."
  type        = string
  default     = "1.1.770"
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default     = {}
}
