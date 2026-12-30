# Real providers: tests plan against a live AWS session (AWS_PROFILE or CI's OIDC role).
provider "aws" {
  region = "us-east-1"
}

provider "awscc" {
  region = "us-east-1"
}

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
  kms_key_arn           = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
  table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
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
    condition     = jsondecode(aws_dms_replication_task.this[0].replication_task_settings).ErrorBehavior.FailOnNoTablesCaptured == false
    error_message = "The task must start when the captured schemas have no tables yet"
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
    condition     = length(aws_vpc_security_group_egress_rule.to_aws_apis) == 1 && aws_vpc_security_group_egress_rule.to_aws_apis[0].cidr_ipv4 == "0.0.0.0/0"
    error_message = "The module creates no VPC endpoints; the instance reaches AWS APIs on 443 through the VPC's endpoints or NAT"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.cluster_from_pipeline) == 0
    error_message = "No cluster rule unless cluster_ingress is set"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.latency) == 0
    error_message = "Alarms are opt-in for Development"
  }
  # DMS records keep their timestamp inside metadata, so delivery goes through Firehose and a transform
  # (tests/cdc_delivery.tftest.hcl covers the Firehose resources)
  assert {
    condition     = module.delivery.delivery_method == "firehose" && module.delivery.channel_arn == ""
    error_message = "DMS must deliver through Firehose, not a Kinesis channel"
  }

  assert {
    condition     = length(jsondecode(aws_dms_replication_task.this[0].table_mappings).rules) == 3
    error_message = "One include rule for public plus excludes for the bookkeeping schemas"
  }
}

run "standalone_without_snapshot" {
  command = plan
  module {
    source = "./modules/cdc-dms"
  }

  variables {
    cluster_ingress = true
    replication     = { initial_snapshot = false }
  }

  assert {
    condition     = aws_dms_replication_task.this[0].migration_type == "cdc"
    error_message = "initial_snapshot = false streams changes only"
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

# Destroy drops only the slot recorded from DMS's own connection (PR #3 review)
run "slot_cleanup_is_scoped_to_recorded_slots" {
  command = plan
  module {
    source = "./modules/cdc-dms"
  }
  assert {
    condition     = terraform_data.slot_record[0].input.users == "'cdc_replicator', 'cdc_replicator_clone'" && terraform_data.slot_record[0].input.owned_slots == "\"dms_cdc\".\"owned_slots\""
    error_message = "The slot is recorded from the replication users' session in the heartbeat schema"
  }
}
