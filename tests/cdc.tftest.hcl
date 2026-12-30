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

# Fixtures use the placeholder account 123456789012 in ARNs (table bucket, ECR image, alarms),
# so tests pass in any account; the module checks such ARNs against the caller's account
override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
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

# The Debezium submodule reads each client subnet's Availability Zone at plan time
override_data {
  target = module.cdc_debezium[0].data.aws_subnet.this["subnet-a"]
  values = { availability_zone = "us-east-1a", vpc_id = "vpc-1" }
}

override_data {
  target = module.cdc_debezium[0].data.aws_subnet.this["subnet-b"]
  values = { availability_zone = "us-east-1b", vpc_id = "vpc-1" }
}

override_data {
  target = module.cdc_debezium[0].data.aws_subnet.this["subnet-c"]
  values = { availability_zone = "us-east-1c", vpc_id = "vpc-1" }
}

variables {
  name_prefix = "test"
}

# ----
# mode = none (FR-001): nothing changes
# ----

run "none_is_default" {
  command = plan

  assert {
    condition     = !contains(keys(local.cluster_parameters), "rds.logical_replication") && !contains(keys(local.cluster_parameters), "max_slot_wal_keep_size")
    error_message = "mode none must not add logical replication parameters"
  }
  assert {
    condition     = length(module.cdc_dms) == 0 && length(module.cdc_debezium) == 0 && length(aws_secretsmanager_secret.password_user) == 0
    error_message = "mode none must not create a pipeline or the replication user"
  }
  assert {
    condition     = output.cdc_mode == "none" && output.cdc_publication_name == null && output.cdc_stream_arn == null
    error_message = "CDC outputs are null in mode none"
  }
  assert {
    condition     = length(terraform_data.setup) == 0
    error_message = "mode none must not request setup"
  }
}

# ----
# mode = external (FR-002, FR-005 - FR-011)
# ----

run "external_prepares_database" {
  command = plan

  variables {
    cdc_config = {
      mode             = "external"
      tables           = { schemas = ["public", "sales"], tables = ["audit.events"] }
      external_sources = { security_group_ids = ["sg-0bbbbbbbbbbbbbbbb"], cidr_blocks = ["10.1.0.0/24"] }
    }
  }

  assert {
    condition     = local.cluster_parameters["rds.logical_replication"].value == "1" && local.cluster_parameters["rds.logical_replication"].apply_method == "pending-reboot"
    error_message = "external mode turns on logical replication (pending reboot)"
  }
  assert {
    condition     = local.cluster_parameters["max_slot_wal_keep_size"].value == "10240"
    error_message = "Development caps slot WAL at 10 GiB"
  }
  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].min_capacity == 0 && aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].seconds_until_auto_pause == 1800
    error_message = "CDC leaves the scale-to-zero settings unchanged (FR-006)"
  }
  assert {
    condition     = contains(keys(aws_secretsmanager_secret.password_user), "cdc_replicator") && contains(keys(aws_secretsmanager_secret_rotation.password_user), "cdc_replicator")
    error_message = "The replication user gets a rotated secret"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "GRANT rds_replication TO \"cdc_replicator\";")
    error_message = "The replication user gets rds_replication"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "ALTER PUBLICATION \"test_cdc\" SET TABLES IN SCHEMA \"public\", TABLES IN SCHEMA \"sales\", TABLE \"audit\".\"events\";")
    error_message = "The publication covers the listed schemas and tables"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "GRANT SELECT ON ALL TABLES IN SCHEMA \"audit\" TO \"cdc_replicator\";")
    error_message = "The replication user can read the schemas of listed tables"
  }
  assert {
    condition     = !anytrue([for s in terraform_data.setup[0].input.statements : strcontains(s, "debezium_cdc") || strcontains(s, "dms_cdc")])
    error_message = "external mode creates no pipeline bookkeeping schema"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.cdc_from_security_groups) == 1 && length(aws_vpc_security_group_ingress_rule.cdc_from_cidr_blocks) == 1 && length(aws_vpc_security_group_ingress_rule.cdc_from_pipeline) == 0
    error_message = "external mode admits only the listed sources"
  }
  assert {
    condition     = length(module.cdc_dms) == 0 && length(module.cdc_debezium) == 0
    error_message = "external mode deploys no pipeline"
  }
  assert {
    condition     = output.cdc_publication_name == "test_cdc" && output.cdc_replication_username == "cdc_replicator" && output.cdc_stream_arn == null
    error_message = "external mode outputs the publication and user, and no stream"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.cdc) == 0
    error_message = "CDC alarms are opt-in for Development"
  }
}

run "external_all_tables" {
  command = plan

  variables {
    cdc_config = { mode = "external", tables = { all = true } }
  }

  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "DO $$ BEGIN IF NOT EXISTS (SELECT FROM pg_catalog.pg_publication WHERE pubname = 'test_cdc') THEN CREATE PUBLICATION \"test_cdc\" FOR ALL TABLES; END IF; END $$;")
    error_message = "all = true publishes every table"
  }
  assert {
    condition     = !anytrue([for s in terraform_data.setup[0].input.statements : startswith(s, "ALTER PUBLICATION \"test_cdc\" SET TABLES")])
    error_message = "An all-tables publication has no table list"
  }
}

run "external_production_alarms" {
  command = plan

  variables {
    environment_type = "Production"
    cdc_config       = { mode = "external" }
  }

  assert {
    condition     = local.cluster_parameters["max_slot_wal_keep_size"].value == "204800"
    error_message = "Production caps slot WAL at 200 GiB"
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.cdc) == 2 && aws_cloudwatch_metric_alarm.cdc["slot-lag"].threshold == 107374182400
    error_message = "Production alarms on slot lag at half the WAL cap, and on transaction log usage"
  }
}

run "consumer_cannot_override_logical_replication" {
  command = plan

  variables {
    cdc_config     = { mode = "external" }
    cluster_config = { cluster_parameters = [{ name = "rds.logical_replication", value = "0" }, { name = "max_slot_wal_keep_size", value = "2048", apply_method = "immediate" }] }
  }

  assert {
    condition     = local.cluster_parameters["rds.logical_replication"].value == "1" && local.cluster_parameters["max_slot_wal_keep_size"].value == "2048"
    error_message = "rds.logical_replication is enforced while the WAL cap can be overridden"
  }
}

# ----
# Pipeline modes: wiring between the root and the submodules
# ----

run "clients_use_given_client_subnets" {
  command = plan

  variables {
    network_config = { client_subnet_ids = ["subnet-x", "subnet-y"] }
    cdc_config = {
      mode                  = "dms"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
    }
  }

  assert {
    condition     = join(",", local.client_subnet_ids) == "subnet-x,subnet-y" && length(data.aws_subnets.client) == 0
    error_message = "Explicit client subnets skip the nonroutable lookup"
  }
  assert {
    condition     = join(",", output.subnet_ids) == "subnet-a,subnet-b,subnet-c"
    error_message = "The cluster stays in the database subnets"
  }
}

run "clients_need_nonroutable_subnets" {
  command = plan

  override_data {
    target = data.aws_subnets.client
    values = { ids = [] }
  }

  # external still rotates the cdc_replicator secret; a pipeline mode would also fail on its own
  # submodule's subnet validation
  variables {
    cdc_config = {
      mode = "external"
    }
  }

  expect_failures = [aws_vpc_security_group_ingress_rule.from_password_rotator]
}

run "no_clients_without_password_users" {
  command = plan

  assert {
    condition     = length(local.client_subnet_ids) == 0
    error_message = "Without password users or a CDC pipeline no clients are placed"
  }
}

run "dms_wiring" {
  command = plan

  variables {
    cdc_config = {
      mode                  = "dms"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
    }
  }

  assert {
    condition     = length(module.cdc_dms) == 1 && length(module.cdc_debezium) == 0
    error_message = "dms mode deploys only the DMS submodule"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.cdc_from_pipeline) == 1 && length(aws_vpc_security_group_ingress_rule.cdc_from_security_groups) == 0
    error_message = "dms mode admits the pipeline on the cluster"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "CREATE SCHEMA IF NOT EXISTS \"dms_cdc\" AUTHORIZATION \"cdc_replicator\";")
    error_message = "dms mode creates the heartbeat schema owned by the replication user"
  }
  assert {
    condition     = keys(terraform_data.password_seed) == ["cdc_replicator"]
    error_message = "The replication user's seed password is set on its role so rotation can log in"
  }
  assert {
    condition     = output.cdc_table_name == "cdc_raw_dms" && output.cdc_table_namespace == "test"
    error_message = "The raw table defaults to <namespace>.cdc_raw_dms"
  }
}

run "debezium_wiring" {
  command = plan

  variables {
    cdc_config = {
      mode                  = "debezium"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
      namespace             = "lake_raw"
    }
  }

  assert {
    condition     = length(module.cdc_debezium) == 1 && length(module.cdc_dms) == 0
    error_message = "debezium mode deploys only the Debezium submodule"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "CREATE SCHEMA IF NOT EXISTS \"debezium_cdc\" AUTHORIZATION \"cdc_replicator\";")
    error_message = "debezium mode creates the offsets schema owned by the replication user"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "ALTER DEFAULT PRIVILEGES FOR ROLE \"cdc_replicator\", \"cdc_replicator_clone\" IN SCHEMA \"debezium_cdc\" GRANT ALL PRIVILEGES ON TABLES TO \"cdc_replicator\";")
    error_message = "Both alternating users can use the offsets table"
  }
  assert {
    condition     = output.cdc_table_name == "cdc_raw_debezium" && output.cdc_table_namespace == "lake_raw"
    error_message = "The raw table defaults to cdc_raw_debezium in the given namespace"
  }
}

# ----
# Contract validation (FR-030)
# ----

run "unknown_mode" {
  command = plan
  variables {
    cdc_config = { mode = "kafka" }
  }
  expect_failures = [var.cdc_config]
}

run "pipeline_needs_bucket" {
  command = plan
  variables {
    cdc_config = { mode = "dms" }
  }
  expect_failures = [var.cdc_config]
}

run "external_rejects_bucket" {
  command = plan
  variables {
    cdc_config = { mode = "external", table_bucket_arn = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake" }
  }
  expect_failures = [var.cdc_config]
}

run "pipeline_needs_writer_role" {
  command = plan
  variables {
    cdc_config = { mode = "debezium", table_bucket_arn = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake" }
  }
  expect_failures = [var.cdc_config]
}

run "external_rejects_writer_role" {
  command = plan
  variables {
    cdc_config = { mode = "external", table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer" }
  }
  expect_failures = [var.cdc_config]
}

run "writer_role_must_be_a_role_arn" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "dms"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:user/test-writer"
    }
  }
  expect_failures = [var.cdc_config]
}

run "bucket_in_other_region" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "dms"
      table_bucket_arn      = "arn:aws:s3tables:eu-west-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
    }
  }
  expect_failures = [aws_rds_cluster_parameter_group.main]
}

run "freshness_too_low" {
  command = plan
  variables {
    cdc_config = { mode = "external", data_freshness_seconds = 299 }
  }
  expect_failures = [var.cdc_config]
}

run "freshness_too_high" {
  command = plan
  variables {
    cdc_config = { mode = "external", data_freshness_seconds = 901 }
  }
  expect_failures = [var.cdc_config]
}

run "external_sources_only_for_external" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "dms"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
      external_sources      = { cidr_blocks = ["10.1.0.0/24"] }
    }
  }
  expect_failures = [var.cdc_config]
}

run "external_sources_reject_open_cidr" {
  command = plan
  variables {
    cdc_config = { mode = "external", external_sources = { cidr_blocks = ["0.0.0.0/0"] } }
  }
  expect_failures = [var.cdc_config]
}

run "reserved_user_name" {
  command = plan
  variables {
    cdc_config   = { mode = "external" }
    users_config = { app_users = { cdc_replicator = {} } }
  }
  expect_failures = [var.users_config]
}

# With CDC off the name is free, so existing configurations keep working
run "reserved_user_name_free_without_cdc" {
  command = plan
  variables {
    users_config = { app_users = { cdc_replicator = {} } }
  }
  assert {
    condition     = contains(keys(output.app_user_connect_arns), "cdc_replicator")
    error_message = "cdc_replicator must be an ordinary user name when CDC is off"
  }
}

run "cache_rule_off_needs_prefix" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "debezium"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
      debezium              = { create_pull_through_cache_rule = false }
    }
  }
  expect_failures = [var.cdc_config]
}

run "invalid_fargate_size" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "debezium"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
      debezium              = { cpu = 512, memory = 512 }
    }
  }
  expect_failures = [var.cdc_config]
}

run "dms_settings_only_for_dms" {
  command = plan
  variables {
    cdc_config = { mode = "external", dms = { instance_class = "dms.t3.small" } }
  }
  expect_failures = [var.cdc_config]
}

# ----
# Environment defaults (plan.md, Environment Configuration)
# ----

run "uat_defaults" {
  command = plan
  variables {
    environment_type = "UAT"
    cdc_config       = { mode = "external" }
  }
  assert {
    condition     = local.cdc_wal_keep_size_gb == 50 && local.cdc_stream_retention_hours == 168 && local.cdc_dms_instance_class == "dms.c6i.large" && !local.cdc_dms_multi_az
    error_message = "UAT: 50 GiB WAL cap, 7-day stream, single-AZ dms.c6i.large"
  }
  assert {
    condition     = local.cdc_debezium_cpu == 1024 && local.cdc_debezium_memory == 2048 && !local.cdc_alarms_enabled
    error_message = "UAT: 1 vCPU / 2 GB Debezium task, alarms opt-in"
  }
}

run "mission_critical_defaults" {
  command = plan
  variables {
    environment_type = "MissionCritical"
    cluster_config   = { size_category = "128G" }
    cdc_config       = { mode = "external" }
  }
  assert {
    condition     = local.cdc_wal_keep_size_gb == 200 && local.cdc_dms_instance_class == "dms.r6i.xlarge" && local.cdc_dms_multi_az
    error_message = "MissionCritical 128G: 200 GiB WAL cap, Multi-AZ dms.r6i.xlarge"
  }
  assert {
    condition     = local.cdc_debezium_cpu == 2048 && local.cdc_debezium_memory == 4096 && local.cdc_alarms_enabled
    error_message = "MissionCritical: 2 vCPU / 4 GB Debezium task, alarms on"
  }
}

run "ephemeral_defaults" {
  command = plan
  variables {
    environment_type = "Ephemeral"
    cdc_config       = { mode = "external", wal_keep_size_gb = 4 }
  }
  assert {
    condition     = local.cdc_dms_instance_class == "dms.t3.small" && local.cdc_stream_retention_hours == 24 && local.cluster_parameters["max_slot_wal_keep_size"].value == "4096"
    error_message = "Ephemeral: dms.t3.small, 24-hour stream, and wal_keep_size_gb overrides the cap"
  }
  assert {
    condition     = aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].min_capacity == 0 && aws_rds_cluster.main[0].serverlessv2_scaling_configuration[0].seconds_until_auto_pause == 300
    error_message = "CDC leaves the Ephemeral scale-to-zero settings unchanged"
  }
}

run "testing_defaults" {
  command = plan
  variables {
    environment_type = "Testing"
    cdc_config       = { mode = "external" }
  }
  assert {
    condition     = local.cdc_wal_keep_size_gb == 10 && local.cdc_stream_retention_hours == 24 && local.cdc_dms_instance_class == "dms.t3.small" && local.cdc_debezium_cpu == 512 && !local.cdc_env.container_insights
    error_message = "Testing: 10 GiB WAL cap, 24-hour stream, dms.t3.small, 0.5 vCPU, no Container Insights"
  }
}

run "none_environment_defaults" {
  command = plan
  variables {
    environment_type = "None"
    cdc_config       = { mode = "external" }
  }
  assert {
    condition     = local.cdc_wal_keep_size_gb == 50 && local.cdc_dms_instance_class == "dms.c6i.large" && !local.cdc_dms_multi_az && local.cdc_debezium_memory == 2048
    error_message = "None: 50 GiB WAL cap, single-AZ dms.c6i.large, 2 GB Debezium task"
  }
}

run "production_container_insights" {
  command = plan
  variables {
    environment_type = "Production"
    cdc_config       = { mode = "external" }
  }
  assert {
    condition     = local.cdc_env.container_insights && local.cdc_dms_multi_az && local.cdc_dms_instance_class == "dms.r6i.large" && local.cdc_stream_retention_hours == 168
    error_message = "Production: Container Insights, Multi-AZ dms.r6i.large, 7-day stream"
  }
}

# ----
# PR #3 review fixes
# ----

run "external_sources_reject_ipv6" {
  command = plan
  variables {
    cdc_config = { mode = "external", external_sources = { cidr_blocks = ["2001:db8::/64"] } }
  }
  expect_failures = [var.cdc_config]
}

run "fargate_4_vcpu_accepts_every_gib" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "debezium"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
      debezium              = { cpu = 4096, memory = 9216 }
    }
  }
  assert {
    condition     = length(module.cdc_debezium) == 1
    error_message = "4 vCPU with 9 GiB is a valid Fargate size"
  }
}

run "none_leaves_key_policy_unchanged" {
  command = plan
  assert {
    condition     = !anytrue([for a in local.kms_log_group_arns : strcontains(a, "/aws/cdc/")])
    error_message = "Without a pipeline the key policy must not gain the CDC log groups"
  }
}

run "pipeline_adds_cdc_logs_to_key_policy" {
  command = plan
  variables {
    cdc_config = {
      mode                  = "dms"
      table_bucket_arn      = "arn:aws:s3tables:us-east-1:123456789012:bucket/test-lake"
      table_writer_role_arn = "arn:aws:iam::123456789012:role/test-writer"
    }
  }
  assert {
    condition     = contains(local.kms_log_group_arns, "arn:aws:logs:us-east-1:123456789012:log-group:/aws/cdc/test/*")
    error_message = "A pipeline's log groups must be encryptable with the key"
  }
}

run "external_rejects_groups_already_allowed" {
  command = plan
  variables {
    network_config = { allowed_security_group_ids = ["sg-0bbbbbbbbbbbbbbbb"] }
    cdc_config = {
      mode             = "external"
      external_sources = { security_group_ids = ["sg-0bbbbbbbbbbbbbbbb", "sg-0cccccccccccccccc"] }
    }
  }
  expect_failures = [var.cdc_config]
}

run "all_tables_reads_every_schema" {
  command = plan
  variables {
    cdc_config = { mode = "external", tables = { all = true } }
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "-- Every table is published, so the initial snapshot must read every schema, including future ones\nGRANT pg_read_all_data TO \"cdc_replicator\", \"cdc_replicator_clone\";")
    error_message = "With all tables the replication users must read every schema"
  }
}

run "listed_tables_revoke_read_all" {
  command = plan
  variables {
    cdc_config = { mode = "external" }
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "REVOKE pg_read_all_data FROM \"cdc_replicator\", \"cdc_replicator_clone\";")
    error_message = "Without all tables the broad read grant must be removed"
  }
}

run "cdc_floor_counts_readers" {
  command = plan
  variables {
    cluster_config = { compute_model = "serverless", reader_count = 1 }
    cdc_config     = { mode = "external" }
  }
  assert {
    condition     = local.cost_cdc_writer_floor_acu_hours == max(730 - local.cost_serverless_active_hours, 0) * 0.5 * 2
    error_message = "The idle floor must cover the writer and its tier-1 reader"
  }
}
