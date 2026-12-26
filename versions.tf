terraform {
  # 1.11 adds write-only arguments (secret_string_wo) used to keep password-user seeds out of state
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # 6.15.0 adds aws_db_proxy.default_auth_scheme; 6.50.0 fixes secret_string_wo values that
      # reference resources created in the same apply
      version               = ">= 6.50, < 7.0"
      configuration_aliases = [aws.pricing]
    }
    random = {
      source = "hashicorp/random"
      # 3.7.0 adds the ephemeral random_password used to seed password-user secrets
      version = ">= 3.7, < 4.0"
    }
  }
}

locals {
  module_version = "v0.1.0"
}
