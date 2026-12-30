# Plan-only Terratest fixture: modules/cdc-debezium called on its own, outside the root module.
# The source cluster, KMS key and table bucket are placeholder ARNs in the caller's account, so this
# configuration is planned, never applied. The network is real and found by the module itself: the VPC tagged NetworkTags = standard and its
# subnets tagged nonroutable.

provider "aws" {}

provider "awscc" {}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  arn_suffix = "${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}"
}

module "cdc_debezium" {
  source = "../../../modules/cdc-debezium"

  name_prefix      = var.name_prefix
  environment_type = "Development"

  source_database = {
    cluster_arn               = "arn:aws:rds:${local.arn_suffix}:cluster:${var.name_prefix}"
    master_secret_arn         = "arn:aws:secretsmanager:${local.arn_suffix}:secret:rds!cluster-fixture-AbCdEf"
    writer_endpoint           = "${var.name_prefix}.cluster-fixture.${data.aws_region.current.region}.rds.amazonaws.com"
    database_name             = "app"
    cluster_security_group_id = "sg-0aaaaaaaaaaaaaaaa"
    secret_arn                = "arn:aws:secretsmanager:${local.arn_suffix}:secret:${var.name_prefix}/users/cdc_replicator-AbCdEf"
    publication_name          = "cdc_fixture_cdc"
  }
  # The pipeline's security group is created, but no rule is added to the placeholder cluster group
  cluster_ingress = false

  kms_key_arn           = "arn:aws:kms:${local.arn_suffix}:key/11111111-2222-3333-4444-555555555555"
  table_bucket_arn      = "arn:aws:s3tables:${local.arn_suffix}:bucket/${var.name_prefix}-lake"
  table_writer_role_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.name_prefix}-lake-writer"
  tables                = { schemas = ["public"] }

  # A year of logs, so the repository-wide Checkov scan holds the fixture to the same bar as examples
  log_retention_days = 365
}
