# ----
# Runner task definition (FR-011, FR-012, FR-014). One-off tasks only: no service, no standing compute.
# ----

locals {
  # Static environment (runner image contract, modules.md section 3). Per-run values (MODE, BUNDLE_KEY,
  # BUNDLE_SHA256, GIT_COMMIT, RUN_ID, RUN_URL, ACTOR) come from RunTask overrides.
  container_environment = [
    for k, v in {
      DB_HOST           = var.database.writer_endpoint
      DB_PORT           = tostring(var.database.port)
      DB_NAME           = var.database.database_name
      DB_USER           = var.database.migrator_username
      AWS_REGION        = local.region
      HISTORY_SCHEMA    = var.history_schema
      MANAGED_SCHEMAS   = join(",", var.managed_schemas)
      LOCK_TIMEOUT      = local.lock_timeout
      STATEMENT_TIMEOUT = local.statement_timeout
      QUEUE_TIMEOUT     = local.queue_timeout
      RUN_TIMEOUT       = local.run_timeout
      ALLOW_VALIDATE    = tostring(local.allow_validate)
      DESTRUCTIVE_GATE  = tostring(local.destructive_gate)
      OUT_OF_ORDER      = tostring(var.execution.out_of_order)
      BASELINE_VERSION  = var.execution.baseline_version == null ? "" : var.execution.baseline_version
      ARTIFACT_BUCKET   = local.bucket_name
      INSTANCE_NAME     = var.instance_name
    } : { name = k, value = v }
  ]
}

resource "aws_ecs_task_definition" "this" {
  count = var.enabled ? 1 : 0

  family                   = local.base_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.runner.cpu)
  memory                   = tostring(var.runner.memory)
  task_role_arn            = aws_iam_role.task[0].arn
  execution_role_arn       = aws_iam_role.execution[0].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.runner.cpu_architecture
  }

  # Scratch space for the bundle, Flyway's work files and the schema dumps
  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([{
    name                   = local.container_name
    image                  = local.image_uri
    essential              = true
    readonlyRootFilesystem = true
    user                   = "10001"
    # Time for the runner's TERM trap to stop the tool and report (FR-027)
    stopTimeout = 120
    environment = local.container_environment

    mountPoints = [{
      sourceVolume  = "tmp"
      containerPath = "/tmp"
      readOnly      = false
    }]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.this[0].name
        awslogs-region        = local.region
        awslogs-stream-prefix = "run"
      }
    }
  }])

  # Copied to each task by the pipeline (--propagate-tags TASK_DEFINITION); StopTask requires it
  tags = merge(local.tags, { (local.instance_tag_key) = local.instance_tag_value })

  lifecycle {
    precondition {
      condition     = local.duration_seconds.lock < local.duration_seconds.statement && local.duration_seconds.statement < local.duration_seconds.run
      error_message = "execution timeouts must satisfy lock_timeout < statement_timeout < run_timeout."
    }
    precondition {
      condition     = !local.env.enhanced || length(local.subnet_ids) >= 2
      error_message = "UAT, Production and MissionCritical need at least 2 subnets (tagged nonroutable, or network.subnet_ids) in different Availability Zones."
    }
  }

  depends_on = [aws_iam_role_policy.execution, aws_iam_role_policy.task]
}
