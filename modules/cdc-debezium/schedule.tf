# ----
# Weekly forced redeploy (FR-027): the task reads the secret only at start, and the alternating-users
# rotator keeps the previous credential valid for a full rotation period (30 days by default)
# ----

resource "aws_scheduler_schedule" "redeploy" {
  #checkov:skip=CKV_AWS_297:The schedule input holds only the ECS cluster and service names; nothing sensitive to encrypt
  count = var.enabled ? 1 : 0

  name                = "${local.base_name}-redeploy"
  description         = "Restarts Debezium Server so it picks up the rotated replication credential"
  schedule_expression = var.redeploy_schedule

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${local.partition}:scheduler:::aws-sdk:ecs:updateService"
    role_arn = aws_iam_role.scheduler[0].arn
    input = jsonencode({
      Cluster            = aws_ecs_cluster.this[0].name
      Service            = aws_ecs_service.this[0].name
      ForceNewDeployment = true
    })

    retry_policy {
      maximum_retry_attempts = 3
    }
  }
}
