# Main AWS provider - uses the current region
provider "aws" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

# Production cluster exercising every root module feature
module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  enabled          = var.enabled
  name_prefix      = var.name_prefix
  tags             = var.tags
  data_tags        = var.data_tags
  environment_type = var.environment_type
  networktags_name = var.networktags_name

  cluster_config = {
    engine_version = "17"
    size_category  = "32G"
    io_optimized   = true
    database_name  = "app"
    cluster_parameters = [
      { name = "log_min_duration_statement", value = "1000", apply_method = "immediate" },
    ]
  }

  network_config = {
    allowed_security_group_ids = var.allowed_security_group_ids
  }

  users_config = {
    app_users = {
      app_rw     = { access = "read_write" }
      app_ro     = { access = "read_only" }
      legacy_app = { access = "read_write", auth = "password" }
    }
    human_users = {
      dba     = { access = "read_write" }
      analyst = {}
    }
  }

  extensions = [
    { name = "pgvector" },
    { name = "postgis" },
    { name = "pg_stat_statements" },
  ]

  compliance_config = {
    audit_logging_enabled = true
  }

  alarms_config = {
    enabled          = true
    create_sns_topic = true
  }

  cost_estimation_config = var.cost_estimation_config
}
