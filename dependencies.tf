# ----
# AWS account, partition, and region data sources
# ----

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

# ----
# Network (FR-015): the VPC tagged <networktags_name> = "standard", its subnets tagged "database" for the
# cluster and "nonroutable" for the clients below. Each can be given instead (network_config); explicit
# database subnets also set the VPC when network_config.vpc_id is empty.
# ----

data "aws_vpc" "standard" {
  count = var.enabled && var.network_config.vpc_id == "" && length(var.network_config.subnet_ids) == 0 ? 1 : 0

  tags = {
    (var.networktags_name) = "standard"
  }
}

data "aws_subnet" "given" {
  count = var.enabled && var.network_config.vpc_id == "" && length(var.network_config.subnet_ids) > 0 ? 1 : 0

  id = var.network_config.subnet_ids[0]
}

data "aws_subnets" "database" {
  count = var.enabled && length(var.network_config.subnet_ids) == 0 ? 1 : 0

  filter {
    name   = "vpc-id"
    values = [local.vpc_id]
  }

  filter {
    name   = "tag:${var.networktags_name}"
    values = ["database"]
  }
}

locals {
  subnet_ids = var.enabled ? (
    length(var.network_config.subnet_ids) > 0 ? var.network_config.subnet_ids : sort(data.aws_subnets.database[0].ids)
  ) : []
}

data "aws_subnet" "database" {
  for_each = toset(local.subnet_ids)

  id = each.value
}

locals {
  vpc_id = !var.enabled ? "" : (
    var.network_config.vpc_id != "" ? var.network_config.vpc_id :
    length(var.network_config.subnet_ids) > 0 ? data.aws_subnet.given[0].vpc_id :
    data.aws_vpc.standard[0].id
  )
  availability_zones = sort(distinct([for s in data.aws_subnet.database : s.availability_zone]))
}

# Database clients the module runs (rotation function, DMS, Debezium) sit in subnets tagged
# nonroutable: the database subnets have no route out, and the module creates no VPC endpoints, so
# clients reach AWS APIs through the VPC's own endpoints or the public endpoints via NAT. The lookup
# depends only on the VPC: referencing cdc_config or users_config here would defer it to apply whenever
# a caller passes a value from a new resource (such as the table bucket ARN), and the CDC subnets with it.
data "aws_subnets" "client" {
  count = var.enabled && length(var.network_config.client_subnet_ids) == 0 ? 1 : 0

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
  # Every client is a password user's consumer: the rotation function, and the CDC pipelines through
  # the replication user
  client_subnet_ids = var.enabled && local.has_password_users ? (
    length(var.network_config.client_subnet_ids) > 0 ? var.network_config.client_subnet_ids : sort(data.aws_subnets.client[0].ids)
  ) : []
}

# ----
# Engine version and instance class
# ----

# Resolves a major ("17") to its latest minor, or confirms a full version ("16.6")
data "aws_rds_engine_version" "this" {
  count = var.enabled ? 1 : 0

  engine  = "aurora-postgresql"
  version = var.cluster_config.engine_version
  latest  = true
}

locals {
  engine_version         = var.enabled ? data.aws_rds_engine_version.this[0].version_actual : ""
  engine_major_version   = tonumber(split(".", var.cluster_config.engine_version)[0])
  parameter_group_family = var.enabled ? data.aws_rds_engine_version.this[0].parameter_group_family : "aurora-postgresql${local.engine_major_version}"
}

# r8g falls back to r7g (and t4g to t3) where the newer class is not offered (plan.md, Compute Resources)
data "aws_rds_orderable_db_instance" "this" {
  count = var.enabled && !local.is_serverless && var.cluster_config.instance_class == null ? 1 : 0

  engine                     = "aurora-postgresql"
  engine_version             = local.engine_version
  preferred_instance_classes = local.preferred_instance_classes
  supports_clusters          = true
}

locals {
  instance_class = local.is_serverless ? "db.serverless" : coalesce(
    var.cluster_config.instance_class,
    try(data.aws_rds_orderable_db_instance.this[0].instance_class, null),
    local.preferred_instance_classes[0],
  )
}

# ----
# Snapshot restore (FR-007)
# ----

data "aws_db_cluster_snapshot" "source" {
  count = var.enabled && local.is_snapshot_restore ? 1 : 0

  db_cluster_snapshot_identifier = var.cluster_config.snapshot_identifier
  include_shared                 = true
}

locals {
  snapshot_engine        = try(data.aws_db_cluster_snapshot.source[0].engine, "")
  snapshot_major_version = try(tonumber(split(".", data.aws_db_cluster_snapshot.source[0].engine_version)[0]), 0)
}
