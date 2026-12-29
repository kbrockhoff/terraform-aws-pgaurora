# ----
# Service: exactly one task, never two at once, because only one reader can use the slot (FR-026)
# ----

resource "aws_ecs_service" "this" {
  count = var.enabled ? 1 : 0

  name             = local.base_name
  cluster          = aws_ecs_cluster.this[0].arn
  task_definition  = aws_ecs_task_definition.this[0].arn
  desired_count    = 1
  launch_type      = "FARGATE"
  platform_version = "LATEST"

  # Stop the old task before starting the new one
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.network.subnet_ids
    security_groups  = [aws_security_group.pipeline[0].id]
    assign_public_ip = false
  }

  propagate_tags        = "SERVICE"
  wait_for_steady_state = false

  tags = var.tags

  lifecycle {
    precondition {
      condition     = !local.env.enhanced || length(local.availability_zones) >= 2
      error_message = "UAT, Production and MissionCritical need network.subnet_ids in at least 2 Availability Zones so the task can move when a zone fails."
    }
  }

  # The task is deleted before the slot clean-up runs on destroy, and starts only after the image
  # source and the delivery channel exist (channels do not backfill records
  # written before they are ACTIVE)
  depends_on = [
    terraform_data.slot_cleanup,
    terraform_data.source_ready,
    module.delivery,
    aws_ecr_pull_through_cache_rule.quay,
    aws_ecr_repository_creation_template.quay,
    aws_iam_role_policy.task,
  ]
}

# Orders the producer after the root module's setup SQL and first rotation (var.source_ready)
resource "terraform_data" "source_ready" {
  count = var.enabled ? 1 : 0

  input = var.source_ready
}
