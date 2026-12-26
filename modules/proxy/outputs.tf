output "proxy_arn" {
  description = "ARN of the RDS Proxy"
  value       = var.enabled ? aws_db_proxy.main[0].arn : ""
}

output "client_connect_arns" {
  description = "Map of user name to the rds-db:connect ARN clients need to connect through the proxy (dbuser:prx-<id>/<user>). Cluster-scoped ARNs do not authorize proxy connections."
  value       = var.enabled ? local.client_connect_arns : {}
}

output "proxy_endpoint" {
  description = "Read-write proxy endpoint. Connect with an IAM auth token generated for this host and TLS."
  value       = var.enabled ? aws_db_proxy.main[0].endpoint : ""
}

output "proxy_reader_endpoint" {
  description = "Read-only proxy endpoint. Empty unless reader_endpoint_enabled."
  value       = var.enabled && var.reader_endpoint_enabled ? aws_db_proxy_endpoint.reader[0].endpoint : ""
}

output "security_group_id" {
  description = "Security group of the proxy. Add ingress rules to it for additional consumers."
  value       = var.enabled ? aws_security_group.proxy[0].id : ""
}

output "role_arn" {
  description = "ARN of the IAM role the proxy uses to connect to the database"
  value       = var.enabled ? aws_iam_role.proxy[0].arn : ""
}
