locals {
  function_name = "${var.name_prefix}-pwrotator"

  # AWS-published alternating-users PostgreSQL rotation application, per partition.
  # GovCloud is pending confirmation of its application ARN; China is not supported by the application.
  application_ids = {
    aws = "arn:aws:serverlessrepo:us-east-1:297356227824:applications/SecretsManagerRDSPostgreSQLRotationMultiUser"
  }
  application_id = lookup(local.application_ids, data.aws_partition.current.partition, null)

  secretsmanager_egress_cidr_blocks = coalesce(var.secretsmanager_egress_cidr_blocks, ["0.0.0.0/0"])

  # Generated passwords are letters and digits only (see the stack parameters in main.tf)
  exclude_punctuation = "true"
}
