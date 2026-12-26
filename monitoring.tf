# ----
# Enhanced Monitoring role (FR-023)
# ----

data "aws_iam_policy_document" "monitoring_assume" {
  count = var.enabled && local.effective_monitoring_interval > 0 ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.${local.dns_suffix}"]
    }
  }
}

resource "aws_iam_role" "monitoring" {
  count = var.enabled && local.effective_monitoring_interval > 0 ? 1 : 0

  name               = "${local.name_prefix}-rds-monitoring"
  description        = "Enhanced Monitoring for the ${local.cluster_identifier} Aurora PostgreSQL cluster"
  assume_role_policy = data.aws_iam_policy_document.monitoring_assume[0].json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-monitoring"
  })
}

resource "aws_iam_role_policy_attachment" "monitoring" {
  count = var.enabled && local.effective_monitoring_interval > 0 ? 1 : 0

  role       = aws_iam_role.monitoring[0].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}
