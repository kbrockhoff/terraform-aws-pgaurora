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

data "aws_caller_identity" "current" {}

# Role the Kinesis channel writes the raw table with. In practice it is created, together with any Lake Formation
# grants on the table, by the process that manages your data lake; the module only attaches its
# delivery policy to it. In an account where Lake Formation governs S3 Tables, also grant the role on
# the namespace and raw table as the root README's "Change data capture" section describes.
resource "aws_iam_role" "lake_writer" {
  name = "${var.name_prefix}-lake-writer"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "kinesis.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } }
    }]
  })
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
    table_writer_role_arn    = aws_iam_role.lake_writer.arn
    tables                   = { schemas = ["public"] }
    remove_tables_on_destroy = true
  }
}
