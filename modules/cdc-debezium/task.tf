# ----
# Task definition: the unmodified upstream Debezium Server image, configured by environment variables
# ----

resource "aws_ecs_task_definition" "this" {
  #checkov:skip=CKV_AWS_336:Debezium Server (Quarkus) writes temporary files under /tmp and /deployments
  count = var.enabled ? 1 : 0

  family                   = local.base_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(local.cpu)
  memory                   = tostring(local.memory)
  task_role_arn            = aws_iam_role.task[0].arn
  execution_role_arn       = aws_iam_role.execution[0].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.engine.cpu_architecture
  }

  container_definitions = jsonencode([{
    name        = "debezium-server"
    image       = local.image_uri
    essential   = true
    environment = local.container_environment
    secrets     = local.container_secrets

    portMappings = [{ containerPort = 8080, protocol = "tcp" }]

    # curl ships in the image (spike S3)
    healthCheck = {
      command     = ["CMD-SHELL", "curl -fs http://localhost:8080/q/health || exit 1"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 180
    }

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.this[0].name
        awslogs-region        = local.region
        awslogs-stream-prefix = "debezium"
      }
    }
  }])

  tags = var.tags

  depends_on = [aws_iam_role_policy.execution]
}
