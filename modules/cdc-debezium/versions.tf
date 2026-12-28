terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.50, < 7.0"
    }
    awscc = {
      source  = "hashicorp/awscc"
      version = ">= 1.112, < 2.0"
    }
  }
}
