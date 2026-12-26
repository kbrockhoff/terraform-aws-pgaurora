output "rotation_lambda_arn" {
  description = "ARN of the password rotation function, for aws_secretsmanager_secret_rotation"
  value       = var.enabled ? aws_serverlessapplicationrepository_cloudformation_stack.rotator[0].outputs["RotationLambdaARN"] : ""
}

output "security_group_id" {
  description = "Security group of the rotation function. Admit it on the database port in the cluster security group."
  value       = var.enabled ? aws_security_group.rotator[0].id : ""
}

output "function_name" {
  description = "Name of the password rotation function"
  value       = var.enabled ? local.function_name : ""
}
