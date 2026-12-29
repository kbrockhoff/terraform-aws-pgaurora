# ----
# Security group (FR-018). The pipeline group has no ingress. The module creates no VPC endpoints:
# AWS APIs are reached through the VPC's own endpoints (private DNS) or the public endpoints via NAT.
# ----

resource "aws_security_group" "pipeline" {
  count = var.enabled ? 1 : 0

  name        = local.base_name
  description = "DMS replication instance for ${var.name_prefix} CDC"
  vpc_id      = local.vpc_id

  tags = merge(var.tags, {
    Name = local.base_name
  })

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = !var.enabled || length(local.subnet_ids) >= 2
      error_message = "Not enough subnets (the replication instance needs 2 or more, in different Availability Zones): tag subnets in the VPC <networktags_name> = nonroutable, or set network.subnet_ids."
    }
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

resource "aws_vpc_security_group_egress_rule" "to_aws_apis" {
  #checkov:skip=CKV_AWS_382:AWS APIs are reached through the VPC's own endpoints or NAT, on 443 only
  count = var.enabled ? 1 : 0

  security_group_id = aws_security_group.pipeline[0].id
  description       = "HTTPS to AWS APIs through the VPC endpoints or NAT"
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
