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

run "development" {
  command = plan

  variables {
    environment_type = "Development"
  }

  assert {
    condition     = length(aws_rds_cluster.main[0].serverlessv2_scaling_configuration) == 1
    error_message = "Development must be serverless"
  }
  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].min_capacity == 0
    error_message = "Development must scale to zero"
  }
  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].seconds_until_auto_pause == 1800
    error_message = "Development auto-pause must be 1800 s"
  }
  assert {
    condition     = length(aws_rds_cluster_instance.main) == 1 && aws_rds_cluster_instance.main["01"].instance_class == "db.serverless"
    error_message = "Development must have one serverless writer"
  }
  assert {
    condition     = aws_rds_cluster.main[0].backup_retention_period == 7
    error_message = "Development backup retention must be 7"
  }
  assert {
    condition     = !aws_rds_cluster.main[0].deletion_protection && aws_rds_cluster.main[0].skip_final_snapshot
    error_message = "Development must not protect against deletion"
  }
  assert {
    condition     = aws_rds_cluster.main[0].apply_immediately
    error_message = "Development must apply immediately"
  }
  assert {
    condition     = aws_cloudwatch_log_group.postgresql[0].retention_in_days == 7
    error_message = "Development log retention must be 7"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].monitoring_interval == 0 && !aws_rds_cluster_instance.main["01"].performance_insights_enabled
    error_message = "Development must not enable monitoring"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.acu) == 0 && length(aws_db_event_subscription.cluster) == 0 && length(aws_sns_topic.alarms) == 0
    error_message = "Development must not create alarms"
  }
  assert {
    condition     = aws_kms_key.main[0].deletion_window_in_days == 7
    error_message = "Development KMS deletion window must be 7"
  }
  assert {
    condition     = !aws_rds_cluster.main[0].enable_http_endpoint && length(terraform_data.setup) == 0
    error_message = "No setup is requested, so the Data API must stay off"
  }
}

run "ephemeral" {
  command = plan

  variables {
    environment_type = "Ephemeral"
  }

  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].seconds_until_auto_pause == 300
    error_message = "Ephemeral auto-pause must be 300 s"
  }
  assert {
    condition     = aws_rds_cluster.main[0].backup_retention_period == 1
    error_message = "Ephemeral backup retention must be 1"
  }
  assert {
    condition     = length(aws_rds_cluster_instance.main) == 1
    error_message = "Ephemeral must have no readers"
  }
}

run "testing" {
  command = plan

  variables {
    environment_type = "Testing"
  }

  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].min_capacity == 0
    error_message = "Testing must scale to zero"
  }
  assert {
    condition     = aws_kms_key.main[0].deletion_window_in_days == 14
    error_message = "Testing KMS deletion window must be 14"
  }
}

run "uat" {
  command = plan

  variables {
    environment_type = "UAT"
  }

  assert {
    condition     = aws_rds_cluster.main[0].skip_final_snapshot && !anytrue([for st in data.aws_iam_policy_document.kms_key_policy[0].statement : st.sid == "DenyKeyDeletionWhileFinalSnapshotKept"])
    error_message = "UAT is non-production: no final snapshot and the key stays deletable"
  }

  assert {
    condition     = length(aws_rds_cluster.main[0].serverlessv2_scaling_configuration) == 0
    error_message = "UAT must be provisioned"
  }
  assert {
    condition     = length(aws_rds_cluster_instance.main) == 2
    error_message = "UAT must have one reader"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].promotion_tier == 0 && aws_rds_cluster_instance.main["02"].promotion_tier == 1
    error_message = "The writer must have promotion tier 0 and readers 1"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].availability_zone != aws_rds_cluster_instance.main["02"].availability_zone
    error_message = "Instances must be spread across Availability Zones"
  }
  assert {
    condition     = aws_rds_cluster.main[0].backup_retention_period == 14 && aws_rds_cluster.main[0].deletion_protection
    error_message = "UAT must keep 14 days of backups and protect against deletion"
  }
  assert {
    condition     = !aws_rds_cluster.main[0].apply_immediately
    error_message = "UAT must not apply immediately"
  }
  assert {
    condition     = aws_cloudwatch_log_group.postgresql[0].retention_in_days == 30
    error_message = "UAT log retention must be 30"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].monitoring_interval == 0 && length(aws_cloudwatch_metric_alarm.cpu) == 0
    error_message = "UAT monitoring and alarms are opt-in"
  }
}

run "production" {
  command = plan

  variables {
    environment_type = "Production"
  }

  assert {
    condition     = !aws_rds_cluster.main[0].skip_final_snapshot && anytrue([for st in data.aws_iam_policy_document.kms_key_policy[0].statement : st.sid == "DenyKeyDeletionWhileFinalSnapshotKept"])
    error_message = "Production keeps a final snapshot and protects its key from deletion"
  }

  assert {
    condition     = length(aws_rds_cluster_instance.main) == 2
    error_message = "Production must have one reader"
  }
  assert {
    condition     = aws_rds_cluster.main[0].backup_retention_period == 30
    error_message = "Production backup retention must be 30"
  }
  assert {
    condition     = aws_cloudwatch_log_group.postgresql[0].retention_in_days == 90
    error_message = "Production log retention must be 90"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].monitoring_interval == 60 && aws_rds_cluster_instance.main["01"].performance_insights_enabled
    error_message = "Production must enable Enhanced Monitoring (60 s) and Performance Insights"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].performance_insights_retention_period == 7
    error_message = "Performance Insights retention must be 7 days"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.cpu) == 2 && length(aws_cloudwatch_metric_alarm.replica_lag) == 1
    error_message = "Production must create CPU and replica lag alarms"
  }
  assert {
    condition     = length(aws_db_event_subscription.cluster) == 1 && length(aws_db_event_subscription.instances) == 1
    error_message = "Production must create availability notifications"
  }
  assert {
    condition     = aws_kms_key.main[0].deletion_window_in_days == 30
    error_message = "Production KMS deletion window must be 30"
  }
}

run "mission_critical" {
  command = plan

  variables {
    environment_type = "MissionCritical"
  }

  assert {
    condition     = length(aws_rds_cluster_instance.main) == 3
    error_message = "MissionCritical must have two readers"
  }
  assert {
    condition     = length(distinct([for i in aws_rds_cluster_instance.main : i.availability_zone])) == 3
    error_message = "MissionCritical instances must be in three Availability Zones"
  }
  assert {
    condition     = aws_rds_cluster.main[0].backup_retention_period == 35
    error_message = "MissionCritical backup retention must be 35"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].monitoring_interval == 15
    error_message = "MissionCritical Enhanced Monitoring interval must be 15 s"
  }
}

run "none_with_explicit_config" {
  command = plan

  variables {
    environment_type = "None"
    cluster_config = {
      compute_model       = "provisioned"
      instance_class      = "db.r7g.xlarge"
      reader_count        = 1
      deletion_protection = false
      apply_immediately   = true
    }
    keep_final_snapshot = false
    compliance_config = {
      backup_retention_days = 10
      log_retention_days    = 14
    }
    monitoring_config = {
      enabled          = true
      interval_seconds = 30
    }
    alarms_config = {
      enabled = true
    }
  }

  assert {
    condition     = aws_rds_cluster_instance.main["01"].instance_class == "db.r7g.xlarge"
    error_message = "An explicit instance class must be used"
  }
  assert {
    condition     = aws_rds_cluster.main[0].backup_retention_period == 10 && aws_cloudwatch_log_group.postgresql[0].retention_in_days == 14
    error_message = "compliance_config must override retention"
  }
  assert {
    condition     = aws_rds_cluster_instance.main["01"].monitoring_interval == 30
    error_message = "monitoring_config.interval_seconds must be used"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.memory) == 2
    error_message = "Explicitly enabled alarms must be created"
  }
}

run "uat_opt_in_serverless_override" {
  command = plan

  variables {
    environment_type = "UAT"
    cluster_config = {
      compute_model = "serverless"
      size_category = "128G"
    }
  }

  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].min_capacity == 4 && aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].max_capacity == 16
    error_message = "An Enhanced serverless override must use the source-derived minimum (4-16 ACU for 128G)"
  }
}

run "disabled" {
  command = plan

  variables {
    enabled = false
    users_config = {
      app_users   = { app = {} }
      human_users = { alice = {} }
    }
  }

  assert {
    condition     = length(aws_rds_cluster.main) == 0 && length(aws_kms_key.main) == 0 && length(aws_security_group.cluster) == 0
    error_message = "enabled = false must create nothing"
  }
  assert {
    condition     = output.cluster_id == "" && output.writer_endpoint == "" && length(output.app_user_connect_arns) == 0
    error_message = "Outputs must be empty when disabled"
  }
}

run "development_keeps_final_snapshot" {
  command = plan

  variables {
    environment_type    = "Development"
    keep_final_snapshot = true
  }

  assert {
    condition     = !aws_rds_cluster.main[0].skip_final_snapshot && anytrue([for st in data.aws_iam_policy_document.kms_key_policy[0].statement : st.sid == "DenyKeyDeletionWhileFinalSnapshotKept"])
    error_message = "keep_final_snapshot = true overrides the environment default and protects the key"
  }
}
