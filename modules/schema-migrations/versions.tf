terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.50"
      # The cost estimate reads the Pricing API, which is in us-east-1 (pass the root's aws.pricing)
      configuration_aliases = [aws.pricing]
    }
  }
}
