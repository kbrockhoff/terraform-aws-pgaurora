# Real providers: tests plan against a live AWS session (AWS_PROFILE or CI's OIDC role).
# Overrides below stand in only for what cannot exist in that account.
provider "aws" {
  region = "us-east-1"
}

provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

provider "awscc" {
  region = "us-east-1"
}

# The subnets below are not real, so neither is their VPC
override_data {
  target = data.aws_vpc.database
  values = {
    id         = "vpc-1"
    cidr_block = "10.0.0.0/16"
    cidr_block_associations = [
      { association_id = "vpc-cidr-assoc-1", cidr_block = "10.0.0.0/16", state = "associated" },
      { association_id = "vpc-cidr-assoc-2", cidr_block = "100.64.0.0/16", state = "associated" },
    ]
  }
}

# Made-up database subnets in three Availability Zones (these four overrides), so tests do not
# depend on the account's network
override_data {
  target = data.aws_subnets.database
  values = { ids = ["subnet-a", "subnet-b", "subnet-c"] }
}

override_data {
  target = data.aws_subnet.database["subnet-a"]
  values = { availability_zone = "us-east-1a", vpc_id = "vpc-1" }
}

override_data {
  target = data.aws_subnet.database["subnet-b"]
  values = { availability_zone = "us-east-1b", vpc_id = "vpc-1" }
}

override_data {
  target = data.aws_subnet.database["subnet-c"]
  values = { availability_zone = "us-east-1c", vpc_id = "vpc-1" }
}

variables {
  name_prefix = "test"
}

run "supported_snapshot" {
  command = plan

  variables {
    cluster_config = {
      snapshot_identifier = "arn:aws:rds:us-east-1:123456789012:cluster-snapshot:source-16"
      engine_version      = "16"
      database_name       = "legacy"
    }
  }

  # The snapshot is made up; the override supplies the engine the module checks
  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "16.6" }
  }

  # The assertion compares the cluster's KMS key with the module's key ARN, unknown in a real plan
  override_resource {
    target          = aws_kms_key.main
    override_during = plan
    values          = { arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555" }
  }

  # database_name is computed when omitted, so plan shows it as unknown rather than null; the restored
  # database is still the one setup targets
  assert {
    condition     = output.database_name == "legacy"
    error_message = "database_name must name the restored database for setup"
  }
  assert {
    condition     = aws_rds_cluster.main[0].manage_master_user_password
    error_message = "RDS must manage the master password after a restore"
  }
  assert {
    condition     = aws_rds_cluster.main[0].kms_key_id == "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
    error_message = "The restored cluster must be encrypted with the module key"
  }
  assert {
    condition     = aws_rds_cluster.main[0].snapshot_identifier == "arn:aws:rds:us-east-1:123456789012:cluster-snapshot:source-16"
    error_message = "The snapshot identifier must be passed to the cluster"
  }
}

run "unsupported_major_snapshot" {
  command = plan

  variables {
    cluster_config = {
      snapshot_identifier = "old-13"
    }
  }

  # The snapshot is made up; the override supplies the engine the module checks
  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "13.12" }
  }

  expect_failures = [aws_rds_cluster.main]
}

run "non_postgresql_snapshot" {
  command = plan

  variables {
    cluster_config = {
      snapshot_identifier = "mysql-snap"
    }
  }

  # The snapshot is made up; the override supplies the engine the module checks
  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-mysql", engine_version = "8.0.mysql_aurora.3.05.2" }
  }

  expect_failures = [aws_rds_cluster.main]
}

run "restored_master_username_in_setup_sql" {
  command = plan

  variables {
    cluster_config = {
      snapshot_identifier = "source-17"
      database_name       = "legacy"
    }
    users_config = {
      app_users = {
        app = { access = "read_write" }
      }
    }
  }

  # The snapshot is made up; the override supplies the engine the module checks
  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "17.4" }
  }

  # Setup SQL names the master user, which a real plan leaves unknown for a restore
  override_resource {
    target          = aws_rds_cluster.main
    override_during = plan
    values = {
      master_username     = "dladmin"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }

  assert {
    condition = anytrue([
      for s in terraform_data.setup[0].input.statements :
      startswith(s, "ALTER DEFAULT PRIVILEGES FOR ROLE \"dladmin\"")
    ])
    error_message = "Default privileges must name the snapshot's master user"
  }
  assert {
    condition     = !anytrue([for s in terraform_data.setup[0].input.statements : strcontains(s, "\"postgres\"")])
    error_message = "The setup SQL must not assume the master user is postgres"
  }
  assert {
    condition     = terraform_data.setup[0].input.database == "legacy"
    error_message = "Setup must run in the restored database named by database_name"
  }
}

# A restored cluster keeps the snapshot's master username, so the collision check runs before setup
run "user_named_after_restored_master" {
  command = plan

  variables {
    cluster_config = {
      snapshot_identifier = "arn:aws:rds:us-east-1:123456789012:cluster-snapshot:source-16"
      engine_version      = "16"
      database_name       = "legacy"
    }
    users_config = {
      app_users = { dbadmin = {} }
    }
  }

  # The snapshot is made up; the override supplies the engine the module checks
  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "16.6" }
  }

  # Setup SQL names the master user, which a real plan leaves unknown for a restore
  override_resource {
    target          = aws_rds_cluster.main
    override_during = plan
    values = {
      master_username     = "dbadmin"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }

  expect_failures = [terraform_data.setup]
}
