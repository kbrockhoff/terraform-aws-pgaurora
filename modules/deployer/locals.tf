locals {
  # Short name of the parent module (repository name without the "terraform-aws-" prefix),
  # used to make deployer policy names unique per module
  module_short_name = "pgaurora"

  policy_name_prefix = "${var.name_prefix}-${local.module_short_name}-deployer"

  # Static keys so for_each is known at plan time; split by concern to stay under the
  # 6,144 character managed policy limit
  policy_documents = var.enabled ? {
    main     = data.aws_iam_policy_document.main[0].json
    database = data.aws_iam_policy_document.database[0].json
    network  = data.aws_iam_policy_document.network[0].json
    iam      = data.aws_iam_policy_document.iam[0].json
  } : {}

  attach_to_role = var.enabled && var.iam_role_name != ""

  # ARN prefixes
  rds_arn    = "arn:${var.partition}:rds:${var.region}:${var.account_id}"
  ec2_arn    = "arn:${var.partition}:ec2:${var.region}:${var.account_id}"
  kms_arn    = "arn:${var.partition}:kms:${var.region}:${var.account_id}"
  logs_arn   = "arn:${var.partition}:logs:${var.region}:${var.account_id}:log-group"
  secret_arn = "arn:${var.partition}:secretsmanager:${var.region}:${var.account_id}:secret"
  iam_arn    = "arn:${var.partition}:iam::${var.account_id}"

  # Exact names the parent module derives from name_prefix
  cluster_identifier = var.name_prefix
  rotator_name       = "${var.name_prefix}-pwrotator"
  rotator_stack_name = "serverlessrepo-${local.rotator_name}"
  # The Serverless Application Repository also looks up this name when it creates the change set
  rotator_sar_stack_name = "aws-serverless-repository-${local.rotator_name}"
  # CloudFormation names the rotator role <stack>-<logical id>-<suffix> and truncates both parts to fit
  # 64 characters (serverlessrepo-sandbox-de-SecretsManagerRDSPostgreS-<suffix> for a 24 character
  # name_prefix), so the name is not predictable. The role is scoped by the tag the password-rotator
  # submodule puts on the stack, which CloudFormation copies to the role.
  rotator_role_pattern = "serverlessrepo-*"
  rotator_tag_key      = "pgaurora:rotator"
  monitoring_role_name = "${var.name_prefix}-rds-monitoring"
  proxy_role_name      = "${var.name_prefix}-proxy"

  # Published rotation application (commercial partition)
  rotator_application_arn = "arn:${var.partition}:serverlessrepo:us-east-1:297356227824:applications/SecretsManagerRDSPostgreSQLRotationMultiUser"

  # Managed policies attached to roles the module (and the rotator stack) creates
  attachable_policy_arns = [
    "arn:${var.partition}:iam::aws:policy/AmazonRDSReadOnlyAccess", # rotator application role
    "arn:${var.partition}:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole",
    "arn:${var.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole",
    "arn:${var.partition}:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole",
  ]
}
