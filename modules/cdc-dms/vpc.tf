# ----
# Network: the VPC tagged <networktags_name> = "standard" and its subnets tagged "nonroutable", for
# the DMS replication instance. Either can be given instead; explicit subnets also set the VPC when no VPC is given.
# ----

data "aws_vpc" "standard" {
  count = var.enabled && local.vpc_id_override == "" && length(local.subnet_ids_override) == 0 ? 1 : 0

  tags = {
    (var.networktags_name) = "standard"
  }
}

data "aws_subnet" "given" {
  count = var.enabled && local.vpc_id_override == "" && length(local.subnet_ids_override) > 0 ? 1 : 0

  id = local.subnet_ids_override[0]
}

data "aws_subnets" "nonroutable" {
  count = var.enabled && length(local.subnet_ids_override) == 0 ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [local.vpc_id]
  }

  filter {
    name   = "tag:${var.networktags_name}"
    values = ["nonroutable"]
  }
}

locals {
  vpc_id_override     = var.network.vpc_id
  subnet_ids_override = var.network.subnet_ids

  vpc_id = !var.enabled ? "" : (
    local.vpc_id_override != "" ? local.vpc_id_override :
    length(local.subnet_ids_override) > 0 ? data.aws_subnet.given[0].vpc_id :
    data.aws_vpc.standard[0].id
  )
  subnet_ids = !var.enabled ? [] : (
    length(local.subnet_ids_override) > 0 ? local.subnet_ids_override : sort(data.aws_subnets.nonroutable[0].ids)
  )
}
