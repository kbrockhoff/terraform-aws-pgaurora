# ----
# Log groups created ahead of the exports so retention and encryption are controlled (FR-021)
# ----

resource "aws_cloudwatch_log_group" "postgresql" {
  count = var.enabled ? 1 : 0

  name              = "/aws/rds/cluster/${local.cluster_identifier}/postgresql"
  retention_in_days = local.effective_log_retention_days
  kms_key_id        = local.kms_key_id

  tags = merge(local.common_data_tags, {
    Name = "/aws/rds/cluster/${local.cluster_identifier}/postgresql"
  })
}
