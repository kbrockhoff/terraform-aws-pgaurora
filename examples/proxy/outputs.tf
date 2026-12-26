output "proxy_endpoint" {
  description = "Read-write proxy endpoint (IAM auth token and TLS required)"
  value       = module.proxy.proxy_endpoint
}

output "proxy_reader_endpoint" {
  description = "Read-only proxy endpoint"
  value       = module.proxy.proxy_reader_endpoint
}

output "app_user_connect_arns" {
  description = "rds-db:connect ARNs to grant to the application roles"
  value       = module.main.app_user_connect_arns
}
