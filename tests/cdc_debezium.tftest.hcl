# Real providers: tests plan against a live AWS session (AWS_PROFILE or CI's OIDC role).
provider "aws" {
  region = "us-east-1"
}

provider "awscc" {
  region = "us-east-1"
}

# Made-up subnets in two Availability Zones (these two overrides)
override_data {
  target = data.aws_subnet.this["subnet-a"]
  values = { availability_zone = "us-east-1a" }
}

override_data {
  target = data.aws_subnet.this["subnet-b"]
  values = { availability_zone = "us-east-1b" }
}

# Fixtures use the placeholder account 123456789012 in ARNs (table bucket, ECR image, alarms),
# so tests pass in any account; the module checks such ARNs against the caller's account
override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

# The subnets are not real, so neither are their route tables
override_data {
  target = data.aws_route_tables.subnet
  values = { ids = ["rtb-0aaaaaaaaaaaaaaaa"] }
}

variables {
  name_prefix = "test-app"
  source_database = {
    cluster_arn               = "arn:aws:rds:us-east-1:123456789012:cluster:test-app"
    master_secret_arn         = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1"
    writer_endpoint           = "test-app.cluster-abc.us-east-1.rds.amazonaws.com"
    database_name             = "app"
    cluster_security_group_id = "sg-0aaaaaaaaaaaaaaaa"
    secret_arn                = "arn:aws:secretsmanager:us-east-1:123456789012:secret:test/users/cdc_replicator-AbCdEf"
    publication_name          = "test_app_cdc"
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
    source = "./modules/cdc-debezium"
  }

  assert {
    condition = !anytrue([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment : strcontains(e.name, "PASSWORD") || strcontains(e.name, "_USER")
    ])
    error_message = "No credential is set as a plain environment variable"
  }
  assert {
    condition = length(jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].secrets) == 4 && alltrue([
      for s in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].secrets : startswith(s.valueFrom, var.source_database.secret_arn)
    ])
    error_message = "Source and offset-store credentials are injected from the replication secret"
  }
  assert {
    condition     = aws_ecs_service.this[0].desired_count == 1 && aws_ecs_service.this[0].deployment_maximum_percent == 100 && aws_ecs_service.this[0].deployment_minimum_healthy_percent == 0
    error_message = "Exactly one task, never two at once"
  }
  assert {
    condition     = aws_ecs_task_definition.this[0].cpu == "512" && aws_ecs_task_definition.this[0].memory == "1024" && aws_ecs_task_definition.this[0].runtime_platform[0].cpu_architecture == "ARM64"
    error_message = "Development runs a 0.5 vCPU / 1 GB ARM64 task"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].image == "123456789012.dkr.ecr.us-east-1.amazonaws.com/test-app-quay/debezium/server:3.8.0.Final@sha256:84565bef40551caa68b4b595085243514b47d02e7ed045156a054bdcceb6f005"
    error_message = "The image is pulled through the cache, pinned by tag and digest"
  }
  assert {
    condition     = aws_ecr_pull_through_cache_rule.quay[0].upstream_registry_url == "quay.io" && aws_ecr_pull_through_cache_rule.quay[0].ecr_repository_prefix == "test-app-quay"
    error_message = "A pull-through cache rule for quay.io is created under the module prefix"
  }
  assert {
    condition     = jsondecode(aws_scheduler_schedule.redeploy[0].target[0].input).ForceNewDeployment == true && aws_scheduler_schedule.redeploy[0].target[0].arn == "arn:aws:scheduler:::aws-sdk:ecs:updateService"
    error_message = "A schedule forces a redeploy to pick up rotated credentials"
  }
  assert {
    condition = contains([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment : "${e.name}=${e.value}"
    ], "DEBEZIUM_SOURCE_SLOT_NAME=test_app_debezium")
    error_message = "The slot name is derived from name_prefix without hyphens"
  }
  assert {
    condition = contains([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment : "${e.name}=${e.value}"
    ], "DEBEZIUM_TRANSFORMS_ROUTE_TOPIC_REPLACEMENT=test-app-cdc-debezium")
    error_message = "Every table is routed to the shared stream"
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 5 && length(aws_vpc_endpoint.s3) == 1
    error_message = "Secrets Manager, Kinesis, Logs, ECR API and ECR DKR interface endpoints, plus the S3 gateway"
  }
  assert {
    condition     = one([for x in aws_ecs_cluster.this[0].setting : x.value]) == "disabled" && length(aws_cloudwatch_metric_alarm.running_tasks) == 0
    error_message = "Container Insights and alarms are off for Development"
  }
}

run "production" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }

  variables {
    environment_type = "Production"
    alarms           = { sns_topic_arn = "arn:aws:sns:us-east-1:123456789012:test-alarms" }
  }

  assert {
    condition     = one([for x in aws_ecs_cluster.this[0].setting : x.value]) == "enabled" && length(aws_cloudwatch_metric_alarm.running_tasks) == 1 && length(aws_cloudwatch_event_rule.task_failed) == 1
    error_message = "Production turns on Container Insights, the running-task alarm and the task-failure rule"
  }
  assert {
    condition     = aws_ecs_task_definition.this[0].cpu == "1024" && aws_ecs_task_definition.this[0].memory == "2048"
    error_message = "Production runs a 1 vCPU / 2 GB task"
  }
}

run "production_needs_two_zones" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }

  variables {
    environment_type = "Production"
    network = {
      vpc_id     = "vpc-1"
      subnet_ids = ["subnet-a"]
    }
  }

  expect_failures = [aws_ecs_service.this]
}

run "managed_properties_cannot_be_overridden" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }

  variables {
    engine = { extra_properties = { "database.password" = "x" } }
  }

  expect_failures = [var.engine]
}

run "existing_cache_rule" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }

  variables {
    image = { create_pull_through_cache_rule = false, repository_prefix = "shared-quay" }
  }

  assert {
    condition     = length(aws_ecr_pull_through_cache_rule.quay) == 0 && startswith(jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].image, "123456789012.dkr.ecr.us-east-1.amazonaws.com/shared-quay/")
    error_message = "An existing cache rule's prefix is used instead of creating one"
  }
}

# The snapshot follows the publication's selection (PR #3 review)
run "snapshot_follows_table_selection" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }
  variables {
    tables = { schemas = ["sales"], tables = ["public.orders"] }
  }
  assert {
    condition = contains(jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment, {
      name = "DEBEZIUM_SOURCE_TABLE_INCLUDE_LIST", value = "sales\\..*,public\\.orders"
    })
    error_message = "Listed schemas and tables become the connector's table include list"
  }
}

run "all_tables_has_no_include_list" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }
  variables {
    tables = { all = true }
  }
  assert {
    condition     = !anytrue([for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment : e.name == "DEBEZIUM_SOURCE_TABLE_INCLUDE_LIST"])
    error_message = "With all tables only the exclude list applies"
  }
}

# Subnets with no route table of their own use the VPC's main table (found by the standalone Terratest)
run "s3_endpoint_falls_back_to_main_route_table" {
  command = plan
  module {
    source = "./modules/cdc-debezium"
  }
  override_data {
    target = data.aws_route_tables.subnet
    values = { ids = [] }
  }
  override_data {
    target = data.aws_route_tables.main
    values = { ids = ["rtb-0mmmmmmmmmmmmmmmm"] }
  }
  assert {
    condition     = toset(aws_vpc_endpoint.s3[0].route_table_ids) == toset(["rtb-0mmmmmmmmmmmmmmmm"])
    error_message = "Subnets without an associated route table use the main route table"
  }
}
