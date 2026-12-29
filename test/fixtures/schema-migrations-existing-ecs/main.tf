# Plan-only Terratest fixture: modules/schema-migrations called on its own, outside the root module.
# An existing ECS cluster, an existing pull-through cache rule and narrowed HTTPS egress.
# Every ID and ARN is a placeholder in the caller's account, so this configuration is planned, never
# applied.

provider "aws" {}

provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  arn_suffix = "${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}"
}

module "migrations" {
  source = "../../../modules/schema-migrations"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  enabled          = var.enabled
  name_prefix      = var.name_prefix
  environment_type = "Development"
  database = {
    cluster_id           = var.name_prefix
    writer_endpoint      = "${var.name_prefix}.cluster-fixture.${data.aws_region.current.region}.rds.amazonaws.com"
    database_name        = "app"
    security_group_id    = "sg-0aaaaaaaaaaaaaaaa"
    migrator_connect_arn = "arn:aws:rds-db:${local.arn_suffix}:dbuser:cluster-FIXTURE0000000000000000/schema_migrator"
  }
  network = {
    vpc_id     = "vpc-0aaaaaaaaaaaaaaaa"
    subnet_ids = ["subnet-0aaaaaaaaaaaaaaaa", "subnet-0bbbbbbbbbbbbbbbb"]
    api_egress = {
      prefix_list_ids = ["pl-63a5400a"]
      cidr_blocks     = ["10.0.200.0/24"]
    }
  }
  kms_key_arn     = "arn:aws:kms:${local.arn_suffix}:key/00000000-0000-0000-0000-000000000000"
  managed_schemas = ["app"]
  pipeline_identity = {
    oidc_provider_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"
    subjects          = ["repo:example-org/example-app:environment:development", "repo:example-org/example-app:pull_request"]
  }

  runner = {
    ecs_cluster_arn                = "arn:aws:ecs:${local.arn_suffix}:cluster/shared-jobs"
    create_pull_through_cache_rule = false
    repository_prefix              = "ecr-public"
  }
}

output "pipeline_role_arn" {
  value = module.migrations.pipeline_role_arn
}

output "pipeline_policy_json" {
  value = module.migrations.pipeline_policy_json
}

output "config_parameter_name" {
  value = module.migrations.config_parameter_name
}

output "monthly_cost_estimate" {
  value = module.migrations.monthly_cost_estimate
}
