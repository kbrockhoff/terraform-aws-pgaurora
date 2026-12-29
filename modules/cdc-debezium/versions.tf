terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.50"
    }
    archive = {
      source = "hashicorp/archive"
      # Required by the shared delivery submodule (Firehose method only)
      version = ">= 2.4"
    }
    awscc = {
      source  = "hashicorp/awscc"
      version = ">= 1.112"
    }
  }
}
