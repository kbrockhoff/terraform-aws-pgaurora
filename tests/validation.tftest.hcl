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

# The subnets are not real, so the nonroutable subnet lookup in their VPC finds nothing; the
# clients reuse the fake IDs so the per-subnet overrides below cover them too
override_data {
  target = data.aws_subnets.client
  values = { ids = ["subnet-a", "subnet-b", "subnet-c"] }
}

# Made-up database subnets in three Availability Zones (these four overrides), so tests do not
# depend on the account's network
override_data {
  target = data.aws_vpc.standard
  values = { id = "vpc-1" }
}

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
  # Only two of the made-up subnets, to trip the three-zone check
  override_data {
    target = data.aws_subnets.database
    values = { ids = ["subnet-a", "subnet-b"] }
  }
  expect_failures = [aws_db_subnet_group.main]
}

run "single_az_rejected" {
  command = plan

  override_data {
    target = data.aws_subnet.given[0]
    values = { vpc_id = "vpc-1" }
  }

  variables {
    network_config = { subnet_ids = ["subnet-a"] }
  }
  expect_failures = [aws_db_subnet_group.main]
}
