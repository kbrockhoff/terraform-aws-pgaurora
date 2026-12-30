variable "enabled" {
  description = "Set to false to prevent the module from creating any resources."
  type        = bool
  default     = true
}

variable "name_prefix" {
  description = "Organization unique prefix to use for resource names. Must match the name_prefix used when deploying the parent module. e.g. 'prod-usw2'."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,22}[a-z0-9]$", var.name_prefix))
    error_message = "The name_prefix value must be between 2 and 24 characters."
  }
}

variable "iam_role_name" {
  description = "Name of an existing IAM role to attach the policies to, typically the role_name output of terraform-aws-cicdrole. Leave empty to only create the policies."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Tags/labels to apply to all resources."
  type        = map(string)
  default     = {}
}

variable "partition" {
  description = "AWS partition"
  type        = string
  default     = "aws"
}

variable "region" {
  description = "AWS region where the parent module is deployed"
  type        = string
}

variable "account_id" {
  description = "AWS account ID where the parent module is deployed"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "The account_id value must be a 12 digit AWS account ID."
  }
}

variable "networktags_name" {
  description = "Name of the network tags key; the VPC is found by the value 'standard' when vpc_id is empty"
  type        = string
  default     = "NetworkTags"
  nullable    = false
}

variable "vpc_id" {
  description = "ID of the VPC the parent module deploys the cluster into. Allows deleting the password rotator's lingering Lambda network interfaces in that VPC only. Empty uses the VPC tagged <networktags_name> = \"standard\"; with no such VPC, no network interface deletion is granted."
  type        = string
  default     = ""

  validation {
    condition     = var.vpc_id == "" || can(regex("^vpc-[0-9a-f]{8,17}$", var.vpc_id))
    error_message = "vpc_id must be empty or a VPC ID (vpc-...)."
  }
}

variable "cdc_modes" {
  description = "Change data capture pipelines the parent module deploys (cdc_config.mode): any of dms and debezium. Each adds its policy, plus a shared cdc-common policy. Empty for modes none and external, which need no extra permissions."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for m in var.cdc_modes : contains(["dms", "debezium"], m)])
    error_message = "cdc_modes may contain only dms and debezium."
  }
}

variable "cdc_table_bucket_arns" {
  description = "S3 table buckets the CDC pipelines write to (cdc_config.table_bucket_arn). Empty allows any table bucket in the account and region."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.cdc_table_bucket_arns : can(regex("^arn:aws[a-z-]*:s3tables:[a-z0-9-]+:[0-9]{12}:bucket/[a-z0-9-]+$", a))])
    error_message = "cdc_table_bucket_arns must be S3 table bucket ARNs."
  }
}

variable "cdc_table_writer_role_arns" {
  description = "Externally managed IAM roles that write the CDC raw tables (cdc_config.table_writer_role_arn). The deployer may pass them to Data Firehose (dms) or Kinesis (debezium) and manage the module's inline delivery policy on them, but not create, delete or change their trust. Required when cdc_modes is not empty. Lake Formation is managed outside the module, so the deployer gets no Lake Formation permissions."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.cdc_table_writer_role_arns : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/[\\w+=,.@/-]+$", a))])
    error_message = "cdc_table_writer_role_arns must be IAM role ARNs."
  }

  validation {
    condition     = length(var.cdc_modes) == 0 || length(var.cdc_table_writer_role_arns) > 0
    error_message = "cdc_table_writer_role_arns is required when cdc_modes is not empty."
  }
}

variable "schema_migrations_enabled" {
  description = "Add the policy for modules/schema-migrations instances (named <name_prefix>-<instance>-migrate): ECS cluster and task definition, artifact bucket, roles, ECR pull-through cache, run configuration parameter, metric filters and the drift schedule. The security group, log group and alarm are covered by the network and main policies."
  type        = bool
  default     = false
}
