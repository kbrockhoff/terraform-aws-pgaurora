# ----
# The cluster VPC: vpc_id, or the VPC tagged <networktags_name> = "standard". A plural lookup, so an
# account without that VPC (or with several) grants no network interface cleanup instead of failing.
# ----

data "aws_vpcs" "standard" {
  count = var.enabled && var.vpc_id == "" ? 1 : 0

  tags = {
    (var.networktags_name) = "standard"
  }
}

locals {
  vpc_id = var.vpc_id != "" ? var.vpc_id : try(one(data.aws_vpcs.standard[0].ids), "")
}
