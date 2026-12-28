# modules/cdc-dms on its own, with mock providers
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
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test-cdc-dms" }
  }
  mock_resource "aws_kinesis_stream" {
    defaults = { arn = "arn:aws:kinesis:us-east-1:123456789012:stream/test-cdc-dms" }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-0123456789abcdef0" }
  }
}

mock_provider "awscc" {}

variables {
  name_prefix = "test"
  source_database = {
    cluster_arn               = "arn:aws:rds:us-east-1:123456789012:cluster:test"
    master_secret_arn         = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1"
    cluster_security_group_id = "sg-0aaaaaaaaaaaaaaaa"
    secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:test/users/cdc_replicator-AbCdEf"
    database_name             = "app"
  }
  network = {
    vpc_id     = "vpc-1"
    subnet_ids = ["subnet-a", "subnet-b"]
  }
  kms_key_arn      = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  table_bucket_arn = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
}

run "development_defaults" {
  command = plan
  module {
    source = "./modules/cdc-dms"
  }

  assert {
    condition     = aws_dms_replication_instance.this[0].replication_instance_class == "dms.t3.small" && !aws_dms_replication_instance.this[0].multi_az
    error_message = "Development uses a single-AZ dms.t3.small"
  }
  assert {
    condition     = aws_dms_replication_task.this[0].migration_type == "full-load-and-cdc"
    error_message = "The initial snapshot is on by default"
  }
  assert {
    condition     = jsondecode(aws_dms_replication_task.this[0].replication_task_settings).TargetMetadata.BatchApplyEnabled == false
    error_message = "Kinesis targets need BatchApplyEnabled = false"
  }
  assert {
    condition     = jsondecode(aws_dms_replication_task.this[0].replication_task_settings).BeforeImageSettings.FieldName == "before_image"
    error_message = "Before images land in before_image"
  }
  assert {
    condition     = aws_dms_endpoint.target[0].extra_connection_attributes == "KinesisEndpointOverride=https://kinesis.us-east-1.amazonaws.com"
    error_message = "With interface endpoints, DMS is pointed at the regional Kinesis hostname"
  }
  assert {
    condition     = aws_dms_endpoint.target[0].kinesis_settings[0].message_format == "json-unformatted" && aws_dms_endpoint.target[0].kinesis_settings[0].include_transaction_details
    error_message = "The target writes plain JSON with transaction details"
  }
  assert {
    condition     = aws_dms_endpoint.source[0].ssl_mode == "verify-full" && aws_dms_endpoint.source[0].postgres_settings[0].plugin_name == "test-decoding"
    error_message = "The source verifies TLS and uses test_decoding"
  }
  assert {
    condition     = aws_dms_endpoint.source[0].password == null && aws_dms_endpoint.source[0].secrets_manager_arn == var.source_database.secret_arn
    error_message = "Credentials come from the secret, never from configuration"
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 2 && length(aws_vpc_security_group_egress_rule.to_aws_apis) == 0
    error_message = "Secrets Manager and Kinesis endpoints are created by default"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.cluster_from_pipeline) == 0
    error_message = "No cluster rule unless cluster_ingress is set"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.latency) == 0
    error_message = "Alarms are opt-in for Development"
  }
  assert {
    condition     = length(jsondecode(aws_dms_replication_task.this[0].table_mappings).rules) == 3
    error_message = "One include rule for public plus excludes for the bookkeeping schemas"
  }
}

run "standalone_without_endpoints_or_snapshot" {
  command = plan
  module {
    source = "./modules/cdc-dms"
  }

  variables {
    cluster_ingress = true
    network = {
      vpc_id               = "vpc-1"
      subnet_ids           = ["subnet-a", "subnet-b"]
      create_vpc_endpoints = false
    }
    replication = { initial_snapshot = false }
  }

  assert {
    condition     = aws_dms_replication_task.this[0].migration_type == "cdc"
    error_message = "initial_snapshot = false streams changes only"
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 0 && length(aws_vpc_security_group_egress_rule.to_aws_apis) == 1
    error_message = "Without endpoints, the pipeline reaches AWS APIs on 443 through the VPC's own path"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.cluster_from_pipeline) == 1
    error_message = "Standalone use can add the cluster ingress rule"
  }
}

run "production" {
  command = plan
  module {
    source = "./modules/cdc-dms"
  }

  variables {
    environment_type = "Production"
    alarms           = { sns_topic_arn = "arn:aws:sns:us-east-1:123456789012:test-alarms" }
  }

  assert {
    condition     = aws_dms_replication_instance.this[0].replication_instance_class == "dms.r6i.large" && aws_dms_replication_instance.this[0].multi_az
    error_message = "Production uses a Multi-AZ dms.r6i.large"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.latency) == 2 && length(aws_dms_event_subscription.task) == 1
    error_message = "Production alarms on latency and task events"
  }
}
