output "rotation_lambda_arn" {
  description = "ARN of the rotation function"
  value       = module.password_rotator.rotation_lambda_arn
}

output "reporting_secret_arn" {
  description = "ARN of the consumer-managed secret"
  value       = aws_secretsmanager_secret.reporting.arn
}
