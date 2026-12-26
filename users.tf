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
# not support ephemeral resources. The characters :/@"'\ are excluded, as for the rotated passwords.
ephemeral "random_password" "seed" {
  for_each = local.enabled_password_users

  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>?"
}

# The seed password is never valid: the role is created without a password, and the first
# rotation (immediately after creation) sets the real password on <name>_clone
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
  secret_string_wo_version = 1

  lifecycle {
    # The write-only payload is not diffed, so a replaced cluster (new endpoint and master secret)
    # needs a new seed version
    replace_triggered_by = [aws_rds_cluster.main[0].cluster_resource_id]
  }
}

module "password_rotator" {
  source = "./modules/password-rotator"

  enabled                   = var.enabled && local.has_password_users
  name_prefix               = local.name_prefix
  subnet_ids                = local.subnet_ids
  vpc_id                    = local.vpc_id
  vpc_cidr_block            = var.enabled ? data.aws_vpc.database[0].cidr_block : ""
  cluster_security_group_id = var.enabled ? aws_security_group.cluster[0].id : ""
  db_port                   = local.db_port
  master_secret_arn         = var.enabled ? aws_rds_cluster.main[0].master_user_secret[0].secret_arn : ""
  kms_key_arn               = local.kms_key_id
  # Every IPv4 CIDR of the VPC: an interface endpoint can sit in subnets of a secondary CIDR
  secretsmanager_egress_cidr_blocks = coalesce(
    var.users_config.secretsmanager_egress_cidr_blocks,
    var.enabled ? sort([for a in data.aws_vpc.database[0].cidr_block_associations : a.cidr_block]) : [],
  )
  log_retention_days = local.effective_log_retention_days
  tags               = local.common_tags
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
