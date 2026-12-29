locals {
  # Short name of the parent module (repository name without the "terraform-aws-" prefix),
  # used to make deployer policy names unique per module
  module_short_name = "pgaurora"

  policy_name_prefix = "${var.name_prefix}-${local.module_short_name}-deployer"

  # Static keys so for_each is known at plan time; split by concern to stay under the
  # 6,144 character managed policy limit
  policy_documents = var.enabled ? merge(
    {
      main     = data.aws_iam_policy_document.main[0].json
      database = data.aws_iam_policy_document.database[0].json
      network  = data.aws_iam_policy_document.network[0].json
      iam      = data.aws_iam_policy_document.iam[0].json
    },
    local.cdc_enabled ? { cdc-common = data.aws_iam_policy_document.cdc_common[0].json } : {},
    local.cdc_dms ? { cdc-dms = data.aws_iam_policy_document.cdc_dms[0].json } : {},
    local.cdc_debezium ? { cdc-debezium = data.aws_iam_policy_document.cdc_debezium[0].json } : {},
    local.schema_migrations_enabled ? { schema-migrations = data.aws_iam_policy_document.schema_migrations[0].json } : {},
  ) : {}

  # ---- Change data capture ----
  cdc_modes    = distinct(var.cdc_modes)
  cdc_enabled  = var.enabled && length(local.cdc_modes) > 0
  cdc_dms      = var.enabled && contains(local.cdc_modes, "dms")
  cdc_debezium = var.enabled && contains(local.cdc_modes, "debezium")

  # Names the CDC submodules derive from name_prefix: <prefix>-cdc-<mode> for the stream, channel,
  # schema registry, pipeline resources and their roles
  cdc_base_names = [for m in local.cdc_modes : "${var.name_prefix}-cdc-${m}"]
  cdc_dms_name   = "${var.name_prefix}-cdc-dms"
  cdc_dbz_name   = "${var.name_prefix}-cdc-debezium"

  kinesis_arn = "arn:${var.partition}:kinesis:${var.region}:${var.account_id}"
  glue_arn    = "arn:${var.partition}:glue:${var.region}:${var.account_id}"
  dms_arn     = "arn:${var.partition}:dms:${var.region}:${var.account_id}"
  ecs_arn     = "arn:${var.partition}:ecs:${var.region}:${var.account_id}"
  cdc_table_bucket_arns = length(var.cdc_table_bucket_arns) > 0 ? var.cdc_table_bucket_arns : [
    "arn:${var.partition}:s3tables:${var.region}:${var.account_id}:bucket/*"
  ]
  # Bucket names, for the bucket's federated catalog in the Glue Data Catalog (s3tablescatalog/<bucket>)
  cdc_table_bucket_names = [for a in local.cdc_table_bucket_arns : element(split("/", a), 1)]

  # Managed policies DMS needs on its account-level service roles
  dms_service_role_policy_arns = [
    "arn:${var.partition}:iam::aws:policy/service-role/AmazonDMSCloudWatchLogsRole",
    "arn:${var.partition}:iam::aws:policy/service-role/AmazonDMSVPCManagementRole",
  ]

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
