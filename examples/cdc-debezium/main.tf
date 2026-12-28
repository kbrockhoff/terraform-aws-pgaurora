# Main AWS provider - uses the current region
provider "aws" {}

# Cloud Control provider for the CDC delivery channel; uses the same region
provider "awscc" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

# Table bucket for the example. In practice this is your data lake's bucket.
resource "aws_s3tables_table_bucket" "lake" {
  name          = "${var.name_prefix}-lake"
  force_destroy = true
}

# Development cluster streaming every change in the public schema to an Iceberg streaming table,
# <namespace>.cdc_raw_debezium, in the table bucket
module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Development"
  tags = {
    Example = "cdc-debezium"
  }

  cluster_config = {
    database_name = "app"
  }

  cdc_config = {
    mode                     = "debezium"
    table_bucket_arn         = aws_s3tables_table_bucket.lake.arn
    tables                   = { schemas = ["public"] }
    remove_tables_on_destroy = true
  }
}
