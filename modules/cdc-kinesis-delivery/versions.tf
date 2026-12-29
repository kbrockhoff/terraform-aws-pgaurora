terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.50"
    }
    archive = {
      source = "hashicorp/archive"
      # Packages the Firehose record transform
      version = ">= 2.4"
    }
    awscc = {
      source = "hashicorp/awscc"
      # Only for awscc_kinesis_channel, which hashicorp/aws does not offer
      version = ">= 1.112"
    }
  }
}
