# ----
# Security groups and private endpoints (FR-018). The pipeline group has no ingress.
# ----

resource "aws_security_group" "pipeline" {
  count = var.enabled ? 1 : 0

  name        = local.base_name
  description = "DMS replication instance for ${var.name_prefix} CDC"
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
  description                  = "PostgreSQL from the ${var.name_prefix} DMS pipeline"
  ip_protocol                  = "tcp"
  from_port                    = var.source_database.port
  to_port                      = var.source_database.port
  referenced_security_group_id = aws_security_group.pipeline[0].id

  tags = var.tags
}

resource "aws_security_group" "endpoints" {
  count = var.enabled && var.network.create_vpc_endpoints ? 1 : 0

  name        = "${local.base_name}-endpoints"
  description = "Interface endpoints used by the ${var.name_prefix} DMS pipeline"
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
  description                  = "HTTPS from the DMS pipeline"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.pipeline[0].id

  tags = var.tags
}

resource "aws_vpc_endpoint" "interface" {
  for_each = var.enabled && var.network.create_vpc_endpoints ? toset(["secretsmanager", "kinesis-streams"]) : toset([])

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
