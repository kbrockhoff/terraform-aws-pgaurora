# ----
# IAM-login users (FR-019, FR-020): connect identifiers for consumers to attach to their own roles
# ----

locals {
  dbuser_arn_prefix = var.enabled ? (
    "arn:${local.partition}:rds-db:${local.region}:${local.account_id}:dbuser:${aws_rds_cluster.main[0].cluster_resource_id}"
  ) : ""

  app_user_connect_arns   = { for k, v in local.iam_users : k => "${local.dbuser_arn_prefix}/${k}" if var.enabled && v.kind == "app" }
  human_user_connect_arns = { for k, v in local.iam_users : k => "${local.dbuser_arn_prefix}/${k}" if var.enabled && v.kind == "human" }

  # Password users only exist when the module is enabled
  enabled_password_users = var.enabled ? local.password_users : {}
}

# ----
# Password users (FR-019a): secret seeded by Secrets Manager through a write-only argument,
# then rotated by the password rotator submodule with the alternating-users strategy
# ----

resource "aws_secretsmanager_secret" "password_user" {
  for_each = local.enabled_password_users

  name                    = "${local.name_prefix}/users/${each.key}"
  description             = "Credentials for database user ${each.key} on ${local.cluster_identifier}"
  kms_key_id              = local.kms_key_id
  recovery_window_in_days = local.env.secret_recovery_window_days

  tags = merge(local.common_data_tags, {
    Name = "${local.name_prefix}/users/${each.key}"
  })
}

# Generated locally and never stored in state or plan output. hashicorp/random is used instead of
# the Secrets Manager ephemeral generator so the module can be tested with mock providers, which do
# not support ephemeral resources. Like the rotated passwords it is 32 letters and digits (about 190
# bits): DMS cannot read a secret whose password holds some punctuation, and it does not say which.
ephemeral "random_password" "seed" {
  for_each = local.enabled_password_users

  length  = 32
  special = false
}

# The seed password is set on the role in the same run, as a SCRAM-SHA-256 verifier computed
# locally (python3), because the multi-user rotation function logs in with the AWSCURRENT
# credentials before it rotates them. The first rotation, right after creation, then moves the
# secret to <name>_clone. If the seed secret write fails after the role was set, taint
# terraform_data.password_seed so both are written again with one new password.
resource "terraform_data" "password_seed" {
  for_each = local.enabled_password_users

  triggers_replace = [
    aws_rds_cluster.main[0].cluster_resource_id,
    aws_secretsmanager_secret.password_user[each.key].id,
  ]

  provisioner "local-exec" {
    command = "sh '${path.module}/templates/set-seed-password.sh'"
    environment = {
      CLUSTER_ARN   = aws_rds_cluster.main[0].arn
      SECRET_ARN    = aws_rds_cluster.main[0].master_user_secret[0].secret_arn
      DATABASE      = local.setup_database
      REGION        = local.region
      ROLE_NAME     = each.key
      SEED_PASSWORD = ephemeral.random_password.seed[each.key].result
    }
  }

  # The role exists once the setup SQL has run
  depends_on = [terraform_data.setup]
}

resource "aws_secretsmanager_secret_version" "password_user_seed" {
  for_each = local.enabled_password_users

  secret_id = aws_secretsmanager_secret.password_user[each.key].id
  secret_string_wo = jsonencode({
    engine    = "postgres"
    host      = aws_rds_cluster.main[0].endpoint
    port      = local.db_port
    dbname    = local.setup_database
    username  = each.key
    password  = ephemeral.random_password.seed[each.key].result
    masterarn = aws_rds_cluster.main[0].master_user_secret[0].secret_arn
  })
  # 2: v0.1.0 wrote a seed that was never set on the role; this rewrites it in the same run as
  # terraform_data.password_seed, so the secret and the role agree
  secret_string_wo_version = 2

  lifecycle {
    # The write-only payload is not diffed, so a new seed on the role (including a replaced cluster,
    # with a new endpoint and master secret) needs a new seed version with the same password
    replace_triggered_by = [terraform_data.password_seed[each.key]]
  }

  depends_on = [terraform_data.password_seed]
}

module "password_rotator" {
  source = "./modules/password-rotator"

  enabled                           = var.enabled && local.has_password_users
  name_prefix                       = local.name_prefix
  subnet_ids                        = local.client_subnet_ids
  vpc_id                            = local.vpc_id
  networktags_name                  = var.networktags_name
  cluster_security_group_id         = var.enabled ? aws_security_group.cluster[0].id : ""
  db_port                           = local.db_port
  master_secret_arn                 = var.enabled ? aws_rds_cluster.main[0].master_user_secret[0].secret_arn : ""
  kms_key_arn                       = local.kms_key_id
  secretsmanager_egress_cidr_blocks = var.users_config.secretsmanager_egress_cidr_blocks
  log_retention_days                = local.effective_log_retention_days
  tags                              = local.common_tags
}

resource "aws_vpc_security_group_ingress_rule" "from_password_rotator" {
  count = var.enabled && local.has_password_users ? 1 : 0

  security_group_id            = aws_security_group.cluster[0].id
  description                  = "PostgreSQL from the password rotation function"
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  referenced_security_group_id = module.password_rotator.security_group_id

  tags = local.common_tags

  lifecycle {
    precondition {
      condition     = length(local.client_subnet_ids) > 0
      error_message = "No subnets tagged ${var.networktags_name} = \"nonroutable\" in ${local.vpc_id} for the rotation function or CDC pipeline. Tag them or set network_config.client_subnet_ids."
    }
  }
}

resource "aws_secretsmanager_secret_rotation" "password_user" {
  #checkov:skip=CKV_AWS_304:The schedule comes from users_config.password_rotation_days (default 30)
  for_each = local.enabled_password_users

  secret_id           = aws_secretsmanager_secret.password_user[each.key].id
  rotation_lambda_arn = module.password_rotator.rotation_lambda_arn
  rotate_immediately  = true

  rotation_rules {
    automatically_after_days = var.users_config.password_rotation_days
  }

  lifecycle {
    # Re-created with a replaced cluster so the immediate rotation replaces the new seed password
    replace_triggered_by = [aws_secretsmanager_secret_version.password_user_seed[each.key]]
  }

  # The roles must exist, and the rotator must reach the cluster, before the first rotation
  depends_on = [
    terraform_data.setup,
    aws_secretsmanager_secret_version.password_user_seed,
    aws_vpc_security_group_ingress_rule.from_password_rotator,
  ]
}
