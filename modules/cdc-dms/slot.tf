# ----
# Destroy-time clean-up of the slot DMS created (FR-021). DMS names its slots itself and decodes with
# test_decoding, so every inactive test_decoding slot in the database is treated as this pipeline's.
# ----

resource "terraform_data" "slot_cleanup" {
  count = var.enabled ? 1 : 0

  input = {
    cluster_arn       = var.source_database.cluster_arn
    master_secret_arn = var.source_database.master_secret_arn
    database          = var.source_database.database_name
    region            = local.region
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
      SLOT_CONDITION = "plugin = 'test_decoding' AND database = current_database()"
    }
  }
}
