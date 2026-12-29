# modules/schema-migrations on its own. Real providers: tests plan against a live AWS session
# (AWS_PROFILE or CI's OIDC role), as the other test files do.
provider "aws" {
  region = "us-east-1"
}

provider "aws" {
  alias  = "pricing"
  region = "us-east-1"
}

# Placeholder account, so the fixture ARNs below match in any account
override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

variables {
  name_prefix = "test-app"
  database = {
    cluster_id           = "test-app"
    writer_endpoint      = "test-app.cluster-abc.us-east-1.rds.amazonaws.com"
    database_name        = "app"
    security_group_id    = "sg-0aaaaaaaaaaaaaaaa"
    migrator_connect_arn = "arn:aws:rds-db:us-east-1:123456789012:dbuser:cluster-ABCDEFGHIJKLMNOP/schema_migrator"
  }
  network = {
    vpc_id     = "vpc-1"
    subnet_ids = ["subnet-a", "subnet-b"]
  }
  kms_key_arn     = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
  managed_schemas = ["app"]
  pipeline_identity = {
    oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
    subjects          = ["repo:example-org/example-app:environment:development"]
  }
  cost_assumptions = {
    enabled = false
  }
}

run "development_defaults" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.failed) == 0
    error_message = "Development has no failure alarm"
  }
  assert {
    condition     = aws_cloudwatch_log_group.this[0].retention_in_days == 7
    error_message = "Development keeps run logs 7 days"
  }
  assert {
    condition     = aws_cloudwatch_log_group.this[0].name == "/aws/rds/cluster/test-app/schema-migrations/default"
    error_message = "The log group sits under the cluster's log prefix, which the cluster key allows"
  }
  assert {
    condition     = aws_s3_bucket.artifacts[0].force_destroy == true
    error_message = "Baseline types can destroy the bucket with its contents"
  }
  assert {
    condition     = local.allow_validate == true
    error_message = "Development allows validate"
  }
  assert {
    condition = alltrue([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment :
      e.value == "false" if e.name == "DESTRUCTIVE_GATE"
    ])
    error_message = "Development has the destructive gate off"
  }
  assert {
    condition = alltrue([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment :
      e.value == "30s" if e.name == "LOCK_TIMEOUT"
    ])
    error_message = "Development uses a 30s lock timeout"
  }
  assert {
    condition = !anytrue([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment :
      strcontains(e.name, "PASSWORD") || startswith(e.name, "MIGRATE_TEST")
    ])
    error_message = "No password or test setting is in the task environment"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].readonlyRootFilesystem == true && jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].user == "10001"
    error_message = "The runner has a read-only root filesystem and a non-root user"
  }
  assert {
    condition     = aws_ecs_task_definition.this[0].cpu == "512" && aws_ecs_task_definition.this[0].memory == "1024" && aws_ecs_task_definition.this[0].runtime_platform[0].cpu_architecture == "ARM64"
    error_message = "The runner is 0.5 vCPU / 1 GB on ARM64 by default"
  }
  assert {
    condition     = length(aws_vpc_security_group_egress_rule.to_aws_apis_any) == 1 && length(aws_vpc_security_group_egress_rule.to_aws_apis_prefix_list) == 0
    error_message = "With no api_egress, one open HTTPS rule is created"
  }
  assert {
    condition     = strcontains(local.image_uri, "123456789012.dkr.ecr.us-east-1.amazonaws.com/test-app-mig-default/kbrockhoff/pgaurora-migrator@sha256:")
    error_message = "The image comes through the pull-through cache, pinned by digest"
  }
  assert {
    condition     = length(aws_scheduler_schedule.drift) == 0 && length(aws_iam_role.scheduler) == 0
    error_message = "No drift schedule by default"
  }
}

run "production_defaults" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  variables {
    environment_type = "Production"
    alarms = {
      sns_topic_arn = "arn:aws:sns:us-east-1:123456789012:test-app-alarms"
    }
    drift_check = {
      schedule = "rate(1 day)"
    }
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.failed) == 1 && aws_cloudwatch_metric_alarm.failed[0].alarm_actions == toset(["arn:aws:sns:us-east-1:123456789012:test-app-alarms"])
    error_message = "Production alarms on failed runs to the topic"
  }
  assert {
    condition     = aws_cloudwatch_log_group.this[0].retention_in_days == 90
    error_message = "Production keeps run logs 90 days"
  }
  assert {
    condition     = aws_s3_bucket.artifacts[0].force_destroy == false
    error_message = "Production keeps the bucket on destroy"
  }
  assert {
    condition     = local.allow_validate == false
    error_message = "Production disables validate by default"
  }
  assert {
    condition = alltrue([
      for e in jsondecode(aws_ecs_task_definition.this[0].container_definitions)[0].environment :
      e.value == "true" if e.name == "DESTRUCTIVE_GATE"
    ])
    error_message = "Production has the destructive gate on"
  }
  assert {
    condition     = length(aws_scheduler_schedule.drift) == 1 && length(aws_iam_role.scheduler) == 1
    error_message = "The drift schedule and its role are created"
  }
}

run "production_extended_retention" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  variables {
    environment_type = "Production"
    alarms = {
      enabled = false
    }
    retention = {
      extended = true
    }
  }

  assert {
    condition     = aws_cloudwatch_log_group.this[0].retention_in_days == 365
    error_message = "Extended retention keeps run logs 365 days"
  }
}

run "disabled" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  variables {
    enabled = false
  }

  assert {
    condition = (length(aws_ecs_cluster.this) + length(aws_ecs_task_definition.this) + length(aws_s3_bucket.artifacts)
      + length(aws_iam_role.pipeline) + length(aws_iam_role.task) + length(aws_iam_role.execution)
      + length(aws_security_group.runner) + length(aws_ssm_parameter.config) + length(aws_cloudwatch_log_group.this)
    + length(aws_ecr_pull_through_cache_rule.ecr_public) + length(aws_cloudwatch_log_metric_filter.failed)) == 0
    error_message = "enabled = false creates nothing"
  }
}

run "trust_policy" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  variables {
    pipeline_identity = {
      oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
      subjects          = ["repo:example-org/example-app:environment:production"]
      repository_ids    = ["123456789"]
    }
  }

  assert {
    condition = alltrue([
      strcontains(aws_iam_role.pipeline[0].assume_role_policy, "token.actions.githubusercontent.com:aud"),
      strcontains(aws_iam_role.pipeline[0].assume_role_policy, "token.actions.githubusercontent.com:sub"),
      strcontains(aws_iam_role.pipeline[0].assume_role_policy, "token.actions.githubusercontent.com:job_workflow_ref"),
      strcontains(aws_iam_role.pipeline[0].assume_role_policy, "kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@refs/tags/v*"),
      strcontains(aws_iam_role.pipeline[0].assume_role_policy, "token.actions.githubusercontent.com:repository_id"),
    ])
    error_message = "The pipeline trust checks audience, subject, the shared workflow and the repository ID"
  }
  # The pipeline policy references role ARNs known only after apply; the Go test checks its Deny
}

run "role_only" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  variables {
    pipeline_identity = {
      create_role = false
    }
  }

  assert {
    condition     = length(aws_iam_role.pipeline) == 0 && output.pipeline_role_arn == null
    error_message = "No pipeline role is created"
  }
}

run "narrowed_egress_existing_cluster" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }

  variables {
    network = {
      vpc_id     = "vpc-1"
      subnet_ids = ["subnet-a", "subnet-b"]
      api_egress = {
        prefix_list_ids = ["pl-63a5400a"]
        cidr_blocks     = ["10.0.200.0/24"]
      }
    }
    runner = {
      ecs_cluster_arn = "arn:aws:ecs:us-east-1:123456789012:cluster/shared-jobs"
    }
  }

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.to_aws_apis_any) == 0 && length(aws_vpc_security_group_egress_rule.to_aws_apis_prefix_list) == 1 && length(aws_vpc_security_group_egress_rule.to_aws_apis_cidr) == 1
    error_message = "Listed HTTPS destinations replace the open rule"
  }
  assert {
    condition     = length(aws_ecs_cluster.this) == 0 && local.ecs_cluster_arn == "arn:aws:ecs:us-east-1:123456789012:cluster/shared-jobs"
    error_message = "An existing ECS cluster is used, not created"
  }
}

# ----
# Validation
# ----

run "bad_instance_name" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    instance_name = "Bad_Name"
  }
  expect_failures = [var.instance_name]
}

run "bad_history_schema" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    history_schema = "Schema-Migrations"
  }
  expect_failures = [var.history_schema]
}

run "empty_managed_schemas" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    managed_schemas = []
  }
  expect_failures = [var.managed_schemas]
}

run "connect_arn_for_another_user" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    database = {
      cluster_id           = "test-app"
      writer_endpoint      = "test-app.cluster-abc.us-east-1.rds.amazonaws.com"
      database_name        = "app"
      security_group_id    = "sg-0aaaaaaaaaaaaaaaa"
      migrator_connect_arn = "arn:aws:rds-db:us-east-1:123456789012:dbuser:cluster-ABCDEFGHIJKLMNOP/app_user"
    }
  }
  expect_failures = [var.database]
}

run "bad_kms_key" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    kms_key_arn = "alias/aws/s3"
  }
  expect_failures = [var.kms_key_arn]
}

run "open_cidr_in_api_egress" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    network = {
      vpc_id     = "vpc-1"
      subnet_ids = ["subnet-a", "subnet-b"]
      api_egress = {
        cidr_blocks = ["0.0.0.0/0"]
      }
    }
  }
  expect_failures = [var.network]
}

run "wildcard_subject" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    pipeline_identity = {
      oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
      subjects          = ["*"]
    }
  }
  expect_failures = [var.pipeline_identity]
}

run "short_session" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    pipeline_identity = {
      oidc_provider_arn    = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
      subjects             = ["repo:example-org/example-app:environment:development"]
      max_session_duration = 900
    }
  }
  expect_failures = [var.pipeline_identity]
}

run "session_shorter_than_run" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    pipeline_identity = {
      oidc_provider_arn    = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
      subjects             = ["repo:example-org/example-app:environment:development"]
      max_session_duration = 3600
    }
  }
  expect_failures = [aws_iam_role.pipeline[0]]
}

run "bad_fargate_size" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    runner = {
      cpu    = 512
      memory = 512
    }
  }
  expect_failures = [var.runner]
}

run "reused_cache_rule_without_prefix" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    runner = {
      create_pull_through_cache_rule = false
    }
  }
  expect_failures = [var.runner]
}

run "bad_duration" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    execution = {
      lock_timeout = "5 seconds"
    }
  }
  expect_failures = [var.execution]
}

run "timeouts_out_of_order" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    execution = {
      lock_timeout      = "20min"
      statement_timeout = "15min"
    }
  }
  expect_failures = [aws_ecs_task_definition.this[0]]
}

run "bad_log_retention" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    retention = {
      log_days = 10
    }
  }
  expect_failures = [var.retention]
}

run "bad_schedule" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    drift_check = {
      schedule = "daily"
    }
  }
  expect_failures = [var.drift_check]
}

run "production_alarm_needs_topic" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    environment_type = "Production"
  }
  expect_failures = [aws_cloudwatch_metric_alarm.failed[0]]
}

run "enhanced_needs_two_subnets" {
  command = plan
  module {
    source = "./modules/schema-migrations"
  }
  variables {
    environment_type = "UAT"
    network = {
      vpc_id     = "vpc-1"
      subnet_ids = ["subnet-a"]
    }
  }
  expect_failures = [aws_ecs_task_definition.this[0]]
}
