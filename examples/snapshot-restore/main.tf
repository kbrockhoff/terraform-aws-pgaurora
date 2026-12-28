# Main AWS provider - uses the current region
provider "aws" {}

# Cloud Control provider for the CDC delivery channel; uses the same region
provider "awscc" {}

# Pricing provider - always uses us-east-1 where the AWS Pricing API is available
provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

locals {
  create_source_snapshot = var.snapshot_identifier == null
  # The ARN is unknown until the snapshot exists. Wrapping it in a string template tells Terraform the
  # value is not null, so the module can plan the restore and reads the snapshot during apply.
  snapshot_identifier = local.create_source_snapshot ? "arn:${trimprefix(aws_db_cluster_snapshot.source[0].db_cluster_snapshot_arn, "arn:")}" : var.snapshot_identifier
}

# ----
# Source: a cluster and a manual snapshot of it, so the example is self-contained.
# Skipped when snapshot_identifier names an existing snapshot.
# ----

module "source" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  enabled          = local.create_source_snapshot
  name_prefix      = "${var.name_prefix}-src"
  environment_type = "Development"
  tags             = { Example = "snapshot-restore" }

  cluster_config = {
    engine_version = var.engine_version
    database_name  = var.database_name
  }
}

resource "aws_db_cluster_snapshot" "source" {
  count = local.create_source_snapshot ? 1 : 0

  db_cluster_identifier          = module.source.cluster_id
  db_cluster_snapshot_identifier = "${var.name_prefix}-seed"

  tags = { Example = "snapshot-restore" }
}

# ----
# Restored cluster: created from the snapshot and re-encrypted with its own module key. It keeps the
# snapshot's databases and master username; setup runs in database_name.
# ----

module "main" {
  source = "../../"

  providers = {
    aws         = aws
    aws.pricing = aws.pricing
  }

  name_prefix      = var.name_prefix
  environment_type = "Development"
  tags             = { Example = "snapshot-restore" }

  cluster_config = {
    snapshot_identifier = local.snapshot_identifier
    engine_version      = var.engine_version # same major version as the snapshot
    database_name       = var.database_name  # the restored database setup runs in
  }

  users_config = {
    app_users = {
      app_rw = {}
    }
  }
}
