# Main AWS provider - uses the current region
provider "aws" {}

# Cloud Control provider for the CDC delivery channel; uses the same region
provider "awscc" {}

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
      app_rw = { access = "read_write" }
      # Migration role for modules/schema-migrations below: owns the objects it creates
      schema_migrator = { access = "read_write", schemas = ["schema_migrations", "public"] }
      app_ro          = { access = "read_only" }
      legacy_app      = { access = "read_write", auth = "password" }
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

  # Prepared for a change data capture tool run outside the module (see examples/cdc-dms and
  # examples/cdc-debezium for module-managed pipelines). The tool reaches the cluster through
  # network_config.allowed_security_group_ids above, so no external_sources are needed.
  cdc_config = {
    mode = "external"
  }

  cost_estimation_config = var.cost_estimation_config
}

data "aws_caller_identity" "current" {}

# GitOps schema migrations for the cluster (modules/schema-migrations); the root module is unchanged
module "migrations" {
  source = "../../modules/schema-migrations"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  enabled          = var.enabled
  name_prefix      = var.name_prefix
  tags             = var.tags
  data_tags        = var.data_tags
  environment_type = var.environment_type
  instance_name    = "app"

  database = {
    cluster_id        = module.main.cluster_id
    writer_endpoint   = module.main.writer_endpoint
    port              = module.main.port
    database_name     = module.main.database_name
    security_group_id = module.main.security_group_id
    # Empty when enabled = false
    migrator_connect_arn = try(module.main.app_user_connect_arns["schema_migrator"], "")
  }
  # network: the VPC tagged NetworkTags = standard and its subnets tagged nonroutable (the defaults)
  kms_key_arn     = module.main.kms_key_arn
  managed_schemas = ["public"]

  # Production only: the caller's production environment, behind its required reviewers
  pipeline_identity = {
    oidc_provider_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"
    subjects          = ["repo:example-org/example-app:environment:production"]
  }

  alarms = {
    sns_topic_arn = module.main.alarm_topic_arn
  }
  retention = {
    # Matches compliance_config.audit_logging_enabled above
    extended = true
  }
  drift_check = {
    schedule = "rate(1 day)"
  }
}
