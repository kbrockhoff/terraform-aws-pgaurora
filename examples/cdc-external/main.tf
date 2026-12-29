# Main AWS provider - uses the current region
provider "aws" {}

# Cloud Control provider for the CDC delivery channel; uses the same region
provider "awscc" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

data "aws_subnets" "database" {
  filter {
    name   = "tag:NetworkTags"
    values = ["database"]
  }
}

data "aws_subnet" "first" {
  id = data.aws_subnets.database.ids[0]
}

# Stands in for the security group of the CDC tool you run yourself
resource "aws_security_group" "cdc_tool" {
  #checkov:skip=CKV2_AWS_5:Stands in for the external CDC tool, which attaches it to its own compute
  name        = "${var.name_prefix}-cdc-tool"
  description = "Example external CDC tool"
  vpc_id      = data.aws_subnet.first.vpc_id
}

# Development cluster prepared for an external CDC tool: logical replication, a rotated
# cdc_replicator user, a publication on the public schema, and ingress for the tool only
module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Development"
  tags = {
    Example = "cdc-external"
  }

  cdc_config = {
    mode             = "external"
    tables           = { schemas = ["public"] }
    external_sources = { security_group_ids = [aws_security_group.cdc_tool.id] }
  }
}
