# Main AWS provider - uses the current region
provider "aws" {}

# Cloud Control provider for the CDC delivery channel; uses the same region
provider "awscc" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

# Standalone use of modules/password-rotator: the consumer creates and rotates its own secret
# for a database user it manages, using the rotation function deployed by the submodule.
module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Development"
  tags             = { Example = "password-rotator" }
}

data "aws_subnets" "nonroutable" {
  filter {
    name   = "vpc-id"
    values = [module.main.vpc_id]
  }

  filter {
    name   = "tag:NetworkTags"
    values = ["nonroutable"]
  }
}

module "password_rotator" {
  source = "../../modules/password-rotator"

  name_prefix = var.name_prefix # the root module creates no rotator here, so the names do not clash
  # Clients run in the nonroutable subnets, which reach Secrets Manager through the VPC's endpoint or NAT
  subnet_ids                = data.aws_subnets.nonroutable.ids
  vpc_id                    = module.main.vpc_id
  cluster_security_group_id = module.main.security_group_id
  master_secret_arn         = module.main.master_secret_arn
  kms_key_arn               = module.main.kms_key_arn
  tags                      = { Example = "password-rotator" }
}

resource "aws_vpc_security_group_ingress_rule" "rotator" {
  security_group_id            = module.main.security_group_id
  description                  = "PostgreSQL from the external password rotator"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = module.password_rotator.security_group_id
}

# A secret for a user created outside the module (for example by a migration tool).
# Deploy in two stages: create the secret, seed it with the user's credentials (engine, host,
# port, dbname, username, password and masterarn), then attach rotation. With
# rotate_immediately = false, Secrets Manager still runs the function's testSecret step when
# rotation is configured, and that test fails until the secret holds valid credentials.
resource "aws_secretsmanager_secret" "reporting" {
  name       = "${var.name_prefix}/external/reporting"
  kms_key_id = module.main.kms_key_arn
}

resource "aws_secretsmanager_secret_rotation" "reporting" {
  secret_id           = aws_secretsmanager_secret.reporting.id
  rotation_lambda_arn = module.password_rotator.rotation_lambda_arn
  rotate_immediately  = false

  rotation_rules {
    automatically_after_days = 30
  }

  depends_on = [aws_vpc_security_group_ingress_rule.rotator]
}
