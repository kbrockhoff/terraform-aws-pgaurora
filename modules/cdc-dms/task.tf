# ----
# Replication task: initial load (optional) and ongoing changes into the shared stream
# ----

resource "aws_dms_replication_task" "this" {
  count = var.enabled ? 1 : 0

  replication_task_id       = local.base_name
  resource_identifier       = local.task_resource_identifier
  migration_type            = var.replication.initial_snapshot ? "full-load-and-cdc" : "cdc"
  replication_instance_arn  = aws_dms_replication_instance.this[0].replication_instance_arn
  source_endpoint_arn       = aws_dms_endpoint.source[0].endpoint_arn
  target_endpoint_arn       = aws_dms_endpoint.target[0].endpoint_arn
  table_mappings            = jsonencode(local.table_mappings)
  replication_task_settings = jsonencode(local.task_settings)
  start_replication_task    = true

  tags = var.tags

  # The task is deleted before the slot clean-up runs on destroy, and starts only once the delivery
  # channel exists: channels do not backfill records written before they are ACTIVE
  depends_on = [terraform_data.slot_cleanup, terraform_data.source_ready, module.delivery]
}

# Orders the producer after the root module's setup SQL and first rotation (var.source_ready)
resource "terraform_data" "source_ready" {
  count = var.enabled ? 1 : 0

  input = var.source_ready
}
