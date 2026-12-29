# Main AWS provider - uses the current region
provider "aws" {}

# Cloud Control provider for the CDC delivery channel; uses the same region
provider "awscc" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

# UAT cluster with one reader, fronted by an RDS Proxy. The proxy supports IAM authentication only,
# so every user here is an IAM user; password users would connect directly to the cluster.
locals {
  iam_users = {
    orders_rw = { access = "read_write" }
    orders_ro = { access = "read_only" }
  }
}

module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "UAT"
  tags             = { Example = "proxy" }

  cluster_config = {
    reader_count  = 1
    database_name = "orders"
  }

  users_config = {
    app_users = local.iam_users
  }
}

module "proxy" {
  source = "../../modules/proxy"

  name_prefix                = var.name_prefix
  cluster_id                 = module.main.cluster_id
  cluster_resource_id        = module.main.cluster_resource_id
  cluster_security_group_id  = module.main.security_group_id
  subnet_ids                 = module.main.subnet_ids
  vpc_id                     = module.main.vpc_id
  kms_key_arn                = module.main.kms_key_arn
  iam_user_names             = keys(local.iam_users)
  reader_endpoint_enabled    = true
  allowed_security_group_ids = var.allowed_security_group_ids
  log_retention_days         = 30
  tags                       = { Example = "proxy" }
}
