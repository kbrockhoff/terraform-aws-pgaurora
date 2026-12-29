# ----
# Destroy-time clean-up of the slot DMS created (FR-021). DMS names its slots itself (a fixed slot name
# would need a native CDC start position, which full-load-and-cdc cannot use), so the slot is
# identified by the connection reading it: just before the task is deleted, the slot held by a session
# of the replication users is recorded in the heartbeat schema, and only recorded slots are dropped
# after the task is gone. Other slots in the database are never touched.
# ----

locals {
  owned_slots_table     = "\"${var.source_database.heartbeat_schema}\".\"owned_slots\""
  slot_connection_users = join(", ", [for u in var.source_database.usernames : "'${u}'"])
}

resource "terraform_data" "slot_cleanup" {
  count = var.enabled ? 1 : 0

  input = {
    cluster_arn       = var.source_database.cluster_arn
    master_secret_arn = var.source_database.master_secret_arn
    database          = var.source_database.database_name
    region            = local.region
    owned_slots       = local.owned_slots_table
    script            = "${path.module}/scripts/drop-slots.sh"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "sh '${self.input.script}'"
    environment = {
      CLUSTER_ARN = self.input.cluster_arn
      SECRET_ARN  = self.input.master_secret_arn
      DATABASE    = self.input.database
      REGION      = self.input.region
      # The table exists once the task has been recorded; without it nothing is dropped
      PRE_SQL        = "CREATE TABLE IF NOT EXISTS ${self.input.owned_slots} (slot_name name PRIMARY KEY)"
      SLOT_CONDITION = "slot_name IN (SELECT slot_name FROM ${self.input.owned_slots})"
      EXTRA_SQL      = "DROP TABLE IF EXISTS ${self.input.owned_slots}"
    }
  }
}

# Destroyed before the task (it depends on it), while DMS still holds its slot
resource "terraform_data" "slot_record" {
  count = var.enabled ? 1 : 0

  input = {
    cluster_arn       = var.source_database.cluster_arn
    master_secret_arn = var.source_database.master_secret_arn
    database          = var.source_database.database_name
    region            = local.region
    owned_slots       = local.owned_slots_table
    users             = local.slot_connection_users
    script            = "${path.module}/scripts/drop-slots.sh"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "sh '${self.input.script}'"
    environment = {
      CLUSTER_ARN = self.input.cluster_arn
      SECRET_ARN  = self.input.master_secret_arn
      DATABASE    = self.input.database
      REGION      = self.input.region
      PRE_SQL     = <<-EOT
        CREATE TABLE IF NOT EXISTS ${self.input.owned_slots} (slot_name name PRIMARY KEY)
        --
        INSERT INTO ${self.input.owned_slots} (slot_name)
        SELECT s.slot_name FROM pg_replication_slots s JOIN pg_stat_activity a ON a.pid = s.active_pid
        WHERE s.database = current_database() AND s.plugin = 'test_decoding' AND a.usename IN (${self.input.users})
        ON CONFLICT DO NOTHING
      EOT
    }
  }

  depends_on = [aws_dms_replication_task.this]
}
