# ----
# Security groups and private endpoints (FR-018). The pipeline group has no ingress.
# ----

resource "aws_security_group" "pipeline" {
  count = var.enabled ? 1 : 0

  name        = local.base_name
  description = "Debezium Server tasks for ${var.name_prefix} CDC"
  vpc_id      = var.network.vpc_id

  tags = merge(var.tags, {
    Name = local.base_name
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_egress_rule" "to_cluster" {
  count = var.enabled ? 1 : 0

  security_group_id            = aws_security_group.pipeline[0].id
  description                  = "PostgreSQL to the source cluster"
  ip_protocol                  = "tcp"
  from_port                    = var.source_database.port
  to_port                      = var.source_database.port
  referenced_security_group_id = var.source_database.cluster_security_group_id

  tags = var.tags
}

resource "aws_vpc_security_group_egress_rule" "to_endpoints" {
  count = var.enabled && var.network.create_vpc_endpoints ? 1 : 0

  security_group_id            = aws_security_group.pipeline[0].id
  description                  = "HTTPS to the pipeline's interface endpoints"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.endpoints[0].id

  tags = var.tags
}

resource "aws_vpc_security_group_egress_rule" "to_aws_apis" {
  #checkov:skip=CKV_AWS_382:Without module endpoints the AWS APIs are reached through the consumer's NAT or existing endpoints, on 443 only
  count = var.enabled && !var.network.create_vpc_endpoints ? 1 : 0

  security_group_id = aws_security_group.pipeline[0].id
  description       = "HTTPS to AWS APIs through the VPC's existing endpoints or NAT"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = var.tags
}

# Standalone use only: the root module owns this rule when it calls the submodule
resource "aws_vpc_security_group_ingress_rule" "cluster_from_pipeline" {
  count = var.enabled && var.cluster_ingress ? 1 : 0

  security_group_id            = var.source_database.cluster_security_group_id
  description                  = "PostgreSQL from the ${var.name_prefix} Debezium pipeline"
  ip_protocol                  = "tcp"
  from_port                    = var.source_database.port
  to_port                      = var.source_database.port
  referenced_security_group_id = aws_security_group.pipeline[0].id

  tags = var.tags
}

resource "aws_security_group" "endpoints" {
  count = var.enabled && var.network.create_vpc_endpoints ? 1 : 0

  name        = "${local.base_name}-endpoints"
  description = "Interface endpoints used by the ${var.name_prefix} Debezium pipeline"
  vpc_id      = var.network.vpc_id

  tags = merge(var.tags, {
    Name = "${local.base_name}-endpoints"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_pipeline" {
  count = var.enabled && var.network.create_vpc_endpoints ? 1 : 0

  security_group_id            = aws_security_group.endpoints[0].id
  description                  = "HTTPS from the Debezium pipeline"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.pipeline[0].id

  tags = var.tags
}

resource "aws_vpc_endpoint" "interface" {
  for_each = var.enabled && var.network.create_vpc_endpoints ? toset(["secretsmanager", "kinesis-streams", "logs", "ecr.api", "ecr.dkr"]) : toset([])

  vpc_id              = var.network.vpc_id
  service_name        = "com.amazonaws.${local.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.network.subnet_ids
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true

  tags = merge(var.tags, {
    Name = "${local.base_name}-${each.key}"
  })
}

# ECR serves image layers from S3, reached through a gateway endpoint on the subnets' route tables. A
# subnet with no explicit association uses the VPC's main route table, so the lookups return lists
# (empty instead of an error) and fall back to the main table.
data "aws_route_tables" "subnet" {
  for_each = local.create_s3_gateway_endpoint ? toset(var.network.subnet_ids) : toset([])

  vpc_id = var.network.vpc_id

  filter {
    name   = "association.subnet-id"
    values = [each.value]
  }
}

data "aws_route_tables" "main" {
  count = local.create_s3_gateway_endpoint ? 1 : 0

  vpc_id = var.network.vpc_id

  filter {
    name   = "association.main"
    values = ["true"]
  }
}

locals {
  s3_gateway_route_table_ids = local.create_s3_gateway_endpoint ? distinct(flatten([
    for r in data.aws_route_tables.subnet : length(r.ids) > 0 ? r.ids : data.aws_route_tables.main[0].ids
  ])) : []
}

data "aws_prefix_list" "s3" {
  count = var.enabled ? 1 : 0

  name = "com.amazonaws.${local.region}.s3"
}

resource "aws_vpc_endpoint" "s3" {
  count = local.create_s3_gateway_endpoint ? 1 : 0

  vpc_id            = var.network.vpc_id
  service_name      = "com.amazonaws.${local.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = local.s3_gateway_route_table_ids

  tags = merge(var.tags, {
    Name = "${local.base_name}-s3"
  })
}

resource "aws_vpc_security_group_egress_rule" "to_s3" {
  count = var.enabled && var.network.create_vpc_endpoints ? 1 : 0

  security_group_id = aws_security_group.pipeline[0].id
  description       = "HTTPS to S3 for ECR image layers"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_prefix_list.s3[0].id

  tags = var.tags
}
