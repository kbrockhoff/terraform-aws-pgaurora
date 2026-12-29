# ----
# Proxy security group, and the cluster ingress rule admitting it
# ----

resource "aws_security_group" "proxy" {
  #checkov:skip=CKV2_AWS_5:Attached to the proxy and its endpoint through vpc_security_group_ids in main.tf
  count = var.enabled ? 1 : 0

  # A generated name lets create_before_destroy create the replacement next to the old group
  name_prefix = "${var.name_prefix}-proxy-"
  description = "RDS Proxy for ${var.cluster_id}"
  vpc_id      = local.vpc_id

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-proxy"
  })

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = !var.enabled || length(local.subnet_ids) >= 2
      error_message = "The proxy needs at least 2 subnets: tag subnets in the VPC <networktags_name> = database, or set subnet_ids."
    }
  }
}

resource "aws_vpc_security_group_ingress_rule" "from_security_groups" {
  count = var.enabled ? length(var.allowed_security_group_ids) : 0

  security_group_id            = aws_security_group.proxy[0].id
  description                  = "PostgreSQL from an allowed security group"
  ip_protocol                  = "tcp"
  from_port                    = var.db_port
  to_port                      = var.db_port
  referenced_security_group_id = var.allowed_security_group_ids[count.index]

  tags = var.tags
}

resource "aws_vpc_security_group_ingress_rule" "from_cidr_blocks" {
  count = var.enabled ? length(var.allowed_cidr_blocks) : 0

  security_group_id = aws_security_group.proxy[0].id
  description       = "PostgreSQL from an allowed CIDR block"
  ip_protocol       = "tcp"
  from_port         = var.db_port
  to_port           = var.db_port
  cidr_ipv4         = var.allowed_cidr_blocks[count.index]

  tags = var.tags
}

resource "aws_vpc_security_group_egress_rule" "to_cluster" {
  count = var.enabled ? 1 : 0

  security_group_id            = aws_security_group.proxy[0].id
  description                  = "PostgreSQL to the Aurora cluster"
  ip_protocol                  = "tcp"
  from_port                    = var.db_port
  to_port                      = var.db_port
  referenced_security_group_id = var.cluster_security_group_id

  tags = var.tags
}

resource "aws_vpc_security_group_ingress_rule" "cluster_from_proxy" {
  count = var.enabled ? 1 : 0

  security_group_id            = var.cluster_security_group_id
  description                  = "PostgreSQL from the RDS Proxy ${var.name_prefix}-proxy"
  ip_protocol                  = "tcp"
  from_port                    = var.db_port
  to_port                      = var.db_port
  referenced_security_group_id = aws_security_group.proxy[0].id

  tags = var.tags
}
