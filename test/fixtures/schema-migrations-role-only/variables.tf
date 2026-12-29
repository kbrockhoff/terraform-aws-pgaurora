variable "name_prefix" {
  description = "Prefix for resource names"
  type        = string
  default     = "sm-fixture"
}

variable "enabled" {
  description = "Set to false to plan the submodule with no resources"
  type        = bool
  default     = true
}
