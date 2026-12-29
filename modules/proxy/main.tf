# ----
# RDS Proxy in front of the cluster (FR-025 - FR-027). IAM authentication end to end:
# clients present IAM auth tokens, and the proxy connects to the database with its own IAM role.
# ----

resource "aws_cloudwatch_log_group" "proxy" {
  #checkov:skip=CKV_AWS_338:Retention is set by log_retention_days; set 365 or more for compliance workloads
  count = var.enabled ? 1 : 0

  name              = "/aws/rds/proxy/${var.name_prefix}-proxy"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = merge(var.tags, {
    Name = "/aws/rds/proxy/${var.name_prefix}-proxy"
  })
}

resource "aws_db_proxy" "main" {
  count = var.enabled ? 1 : 0

  name                   = "${var.name_prefix}-proxy"
  engine_family          = "POSTGRESQL"
  default_auth_scheme    = "IAM_AUTH"
  role_arn               = aws_iam_role.proxy[0].arn
  vpc_subnet_ids         = local.subnet_ids
  vpc_security_group_ids = [aws_security_group.proxy[0].id]
  require_tls            = true
  idle_client_timeout    = var.pool_config.idle_client_timeout
  debug_logging          = var.debug_logging

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-proxy"
  })

  depends_on = [
    aws_cloudwatch_log_group.proxy,
    aws_iam_role_policy.connect,
  ]
}

resource "aws_db_proxy_default_target_group" "main" {
  count = var.enabled ? 1 : 0

  db_proxy_name = aws_db_proxy.main[0].name

  connection_pool_config {
    connection_borrow_timeout    = var.pool_config.connection_borrow_timeout
    max_connections_percent      = var.pool_config.max_connections_percent
    max_idle_connections_percent = var.pool_config.max_idle_connections_percent
    session_pinning_filters      = var.pool_config.session_pinning_filters
    init_query                   = var.pool_config.init_query
  }

  lifecycle {
    # A replaced proxy keeps its name, so re-apply the pool settings to the new proxy
    replace_triggered_by = [aws_db_proxy.main[0].id]
  }
}

resource "aws_db_proxy_target" "cluster" {
  count = var.enabled ? 1 : 0

  db_proxy_name         = aws_db_proxy.main[0].name
  target_group_name     = aws_db_proxy_default_target_group.main[0].name
  db_cluster_identifier = var.cluster_id

  lifecycle {
    # A replaced proxy keeps its name, so register the cluster with the new proxy
    replace_triggered_by = [aws_db_proxy.main[0].id]
  }
}

resource "aws_db_proxy_endpoint" "reader" {
  count = var.enabled && var.reader_endpoint_enabled ? 1 : 0

  db_proxy_name          = aws_db_proxy.main[0].name
  db_proxy_endpoint_name = "${var.name_prefix}-proxy-ro"
  vpc_subnet_ids         = local.subnet_ids
  vpc_security_group_ids = [aws_security_group.proxy[0].id]
  target_role            = "READ_ONLY"

  tags = merge(var.tags, {
    Name = "${var.name_prefix}-proxy-ro"
  })

  depends_on = [
    aws_db_proxy_target.cluster,
  ]
}
