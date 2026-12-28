# Mock providers: no AWS credentials or network access needed
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com", reverse_dns_prefix = "com.amazonaws" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1" }
  }
  mock_data "aws_vpc" {
    defaults = {
      cidr_block = "10.0.0.0/16"
      cidr_block_associations = [
        { association_id = "vpc-cidr-assoc-1", cidr_block = "10.0.0.0/16", state = "associated" },
        { association_id = "vpc-cidr-assoc-2", cidr_block = "100.64.0.0/16", state = "associated" },
      ]
    }
  }
  mock_data "aws_rds_engine_version" {
    defaults = { version_actual = "17.4", parameter_group_family = "aurora-postgresql17" }
  }
  mock_data "aws_rds_orderable_db_instance" {
    defaults = { instance_class = "db.r8g.large" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test-rds-monitoring" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:123456789012:test-alarms" }
  }
  mock_resource "aws_rds_cluster" {
    defaults = {
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }
}

mock_provider "aws" {
  alias = "pricing"
}

mock_provider "awscc" {}

# Three database subnets in three Availability Zones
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

  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "16.6" }
  }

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

  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "17.4" }
  }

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

  override_data {
    target = data.aws_db_cluster_snapshot.source
    values = { engine = "aurora-postgresql", engine_version = "16.6" }
  }

  override_resource {
    target          = aws_kms_key.main
    override_during = plan
    values          = { arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555" }
  }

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
