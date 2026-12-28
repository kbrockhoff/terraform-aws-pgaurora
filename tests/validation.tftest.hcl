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
    defaults = { cidr_block = "10.0.0.0/16" }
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

run "unsupported_engine_major" {
  command = plan
  variables {
    cluster_config = { engine_version = "14" }
  }
  expect_failures = [var.cluster_config]
}

run "unknown_size_category" {
  command = plan
  variables {
    cluster_config = { size_category = "64G" }
  }
  expect_failures = [var.cluster_config]
}

run "too_many_readers" {
  command = plan
  variables {
    cluster_config = { reader_count = 16 }
  }
  expect_failures = [var.cluster_config]
}

run "fractional_reader_count" {
  command = plan
  variables {
    cluster_config = { reader_count = 0.5 }
  }
  expect_failures = [var.cluster_config]
}

run "master_role_as_user" {
  command = plan
  variables {
    users_config = {
      human_users = { postgres = {} }
    }
  }
  expect_failures = [var.users_config]
}

run "clone_name_collision" {
  command = plan
  variables {
    users_config = {
      app_users   = { app = { auth = "password" } }
      human_users = { app_clone = {} }
    }
  }
  expect_failures = [var.users_config]
}

run "invalid_user_name" {
  command = plan
  variables {
    users_config = {
      app_users = { "Bad-Name" = {} }
    }
  }
  expect_failures = [var.users_config]
}

run "invalid_access_level" {
  command = plan
  variables {
    users_config = {
      human_users = { alice = { access = "admin" } }
    }
  }
  expect_failures = [var.users_config]
}

run "unknown_extension" {
  command = plan
  variables {
    extensions = [{ name = "timescaledb" }]
  }
  expect_failures = [aws_rds_cluster.main]
}

run "conflicting_encryption_config" {
  command = plan
  variables {
    encryption_config = {
      create_kms_key               = true
      kms_key_id                   = "arn:aws:kms:us-east-1:123456789012:key/abc"
      kms_key_deletion_window_days = 14
    }
  }
  expect_failures = [var.encryption_config]
}

run "conflicting_alarm_topic" {
  command = plan
  variables {
    alarms_config = { create_sns_topic = false }
  }
  expect_failures = [var.alarms_config]
}

run "invalid_log_retention" {
  command = plan
  variables {
    compliance_config = { log_retention_days = 10 }
  }
  expect_failures = [var.compliance_config]
}

run "mission_critical_needs_three_azs" {
  command = plan
  variables {
    environment_type = "MissionCritical"
  }
  override_data {
    target = data.aws_subnets.database
    values = { ids = ["subnet-a", "subnet-b"] }
  }
  expect_failures = [aws_db_subnet_group.main]
}

run "single_az_rejected" {
  command = plan
  variables {
    network_config = { subnet_ids = ["subnet-a"] }
  }
  expect_failures = [aws_db_subnet_group.main]
}
