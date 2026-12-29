# Main AWS provider - uses the current region
provider "aws" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

locals {
  migrator = "schema_migrator"
}

# Development cluster with the migration role: an IAM read-write app user whose schemas include the
# history schema, so the setup creates both and lets the migrator create objects in them
module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Development"
  tags = {
    Example = "schema-migrations"
  }

  cluster_config = {
    database_name = "app"
  }

  users_config = {
    app_users = {
      (local.migrator) = { auth = "iam", access = "read_write", schemas = ["schema_migrations", "app"] }
      app_rw           = { access = "read_write", schemas = ["app"] }
    }
    human_users = {
      reporting = { access = "read_only", schemas = ["app"] }
    }
  }
}

# The migration runner, the pipeline role and the run configuration for the shared workflow
module "migrations" {
  source = "../../modules/schema-migrations"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Development"
  instance_name    = "app"
  tags = {
    Example = "schema-migrations"
  }

  database = {
    cluster_id           = module.main.cluster_id
    writer_endpoint      = module.main.writer_endpoint
    port                 = module.main.port
    database_name        = module.main.database_name
    security_group_id    = module.main.security_group_id
    migrator_username    = local.migrator
    migrator_connect_arn = module.main.app_user_connect_arns[local.migrator]
  }
  # network: the VPC tagged NetworkTags = standard and its subnets tagged nonroutable (the defaults)
  kms_key_arn     = module.main.kms_key_arn
  managed_schemas = ["app"]

  # This environment's subjects only: pull requests and the development environment
  pipeline_identity = {
    oidc_provider_arn = var.oidc_provider_arn
    subjects = [
      "repo:example-org/example-app:pull_request",
      "repo:example-org/example-app:environment:development",
    ]
  }
}
