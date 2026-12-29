# ----
# Subnet group and cluster security group (FR-014, FR-015)
# ----

resource "aws_db_subnet_group" "main" {
  count = var.enabled ? 1 : 0

  name        = local.name_prefix
  description = "Database subnets for the ${local.cluster_identifier} Aurora PostgreSQL cluster"
  subnet_ids  = local.subnet_ids

  tags = merge(local.common_tags, {
    Name = local.name_prefix
  })

  lifecycle {
    precondition {
      condition     = length(local.availability_zones) >= 2
      error_message = "The database subnets must span at least 2 Availability Zones."
    }
    precondition {
      condition     = local.effective_reader_count < 2 || length(local.availability_zones) >= 3
      error_message = "Two or more readers (MissionCritical) need database subnets in at least 3 Availability Zones so every instance is in a distinct zone."
    }
  }
}

# No inline rules and no egress: Aurora needs no outbound path, and ingress is only what consumers list
resource "aws_security_group" "cluster" {
  count = var.enabled ? 1 : 0

  name        = "${local.name_prefix}-db"
  description = "Aurora PostgreSQL cluster ${local.cluster_identifier}"
  vpc_id      = local.vpc_id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-db"
  })

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = length(local.subnet_ids) > 0
      error_message = "No database subnets: tag subnets in ${local.vpc_id} ${var.networktags_name} = \"database\", or set network_config.subnet_ids."
    }
    precondition {
      condition     = alltrue([for s in data.aws_subnet.database : s.vpc_id == local.vpc_id])
      error_message = "Every database subnet must be in ${local.vpc_id} (network_config.vpc_id, or the VPC tagged ${var.networktags_name} = \"standard\")."
    }
  }
}

# count, not for_each: security group IDs are often unknown until apply
resource "aws_vpc_security_group_ingress_rule" "from_security_groups" {
  count = var.enabled ? length(var.network_config.allowed_security_group_ids) : 0

  security_group_id            = aws_security_group.cluster[0].id
  description                  = "PostgreSQL from an allowed security group"
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = var.network_config.allowed_security_group_ids[count.index]

  tags = local.common_tags
}

resource "aws_vpc_security_group_ingress_rule" "from_cidr_blocks" {
  count = var.enabled ? length(var.network_config.allowed_cidr_blocks) : 0

  security_group_id = aws_security_group.cluster[0].id
  description       = "PostgreSQL from an allowed CIDR block"
  ip_protocol       = "tcp"
  from_port         = local.db_port
  to_port           = local.db_port
  cidr_ipv4         = var.network_config.allowed_cidr_blocks[count.index]

  tags = local.common_tags
}

# ----
# Change data capture sources (FR-011): consumer-listed sources in external mode, the pipeline otherwise
# ----

# The count follows the list length, so it is known even for groups created in the same apply; a
# group network_config already allows is rejected by validation (AWS refuses duplicate rules)
resource "aws_vpc_security_group_ingress_rule" "cdc_from_security_groups" {
  count = local.cdc_enabled && local.cdc_mode == "external" ? length(var.cdc_config.external_sources.security_group_ids) : 0

  security_group_id            = aws_security_group.cluster[0].id
  description                  = "PostgreSQL logical replication from an external CDC tool"
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = var.cdc_config.external_sources.security_group_ids[count.index]

  tags = local.common_tags
}

resource "aws_vpc_security_group_ingress_rule" "cdc_from_cidr_blocks" {
  count = local.cdc_enabled && local.cdc_mode == "external" ? length(var.cdc_config.external_sources.cidr_blocks) : 0

  security_group_id = aws_security_group.cluster[0].id
  description       = "PostgreSQL logical replication from an external CDC tool"
  ip_protocol       = "tcp"
  from_port         = local.db_port
  to_port           = local.db_port
  cidr_ipv4         = var.cdc_config.external_sources.cidr_blocks[count.index]

  tags = local.common_tags
}

resource "aws_vpc_security_group_ingress_rule" "cdc_from_pipeline" {
  count = local.cdc_pipeline != null ? 1 : 0

  security_group_id            = aws_security_group.cluster[0].id
  description                  = "PostgreSQL logical replication from the ${local.cdc_pipeline} CDC pipeline"
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = local.cdc_pipeline_security_group_id

  tags = local.common_tags
}
