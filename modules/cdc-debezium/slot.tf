# ----
# Destroy-time clean-up (FR-021): drop the Debezium slot and its offsets table after the service is
# gone, so an abandoned slot cannot hold WAL and a later re-enable starts from a fresh snapshot
# ----

resource "terraform_data" "slot_cleanup" {
  count = var.enabled ? 1 : 0

  input = {
    cluster_arn       = var.source_database.cluster_arn
    master_secret_arn = var.source_database.master_secret_arn
    database          = var.source_database.database_name
    region            = local.region
    slot_name         = local.slot_name
    offsets_table     = "${var.source_database.offsets_schema}.${local.offsets_table}"
    script            = "${path.module}/scripts/drop-slots.sh"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "sh '${self.input.script}'"
    environment = {
      CLUSTER_ARN    = self.input.cluster_arn
      SECRET_ARN     = self.input.master_secret_arn
      DATABASE       = self.input.database
      REGION         = self.input.region
      SLOT_CONDITION = "slot_name = '${self.input.slot_name}'"
      EXTRA_SQL      = "DROP TABLE IF EXISTS ${self.input.offsets_table}"
    }
  }
}
