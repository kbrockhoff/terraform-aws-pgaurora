data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region
  dns_suffix = data.aws_partition.current.dns_suffix

  # Defaults per environment type (specs/002-cdc-streaming/plan.md, Compute Resources)
  environment_defaults = {
    None            = { instance_class = "dms.c6i.large", multi_az = false, allocated_storage = 50, stream_retention_hours = 24, alarms = false }
    Ephemeral       = { instance_class = "dms.t3.small", multi_az = false, allocated_storage = 50, stream_retention_hours = 24, alarms = false }
    Development     = { instance_class = "dms.t3.small", multi_az = false, allocated_storage = 50, stream_retention_hours = 24, alarms = false }
    Testing         = { instance_class = "dms.t3.small", multi_az = false, allocated_storage = 50, stream_retention_hours = 24, alarms = false }
    UAT             = { instance_class = "dms.c6i.large", multi_az = false, allocated_storage = 50, stream_retention_hours = 168, alarms = false }
    Production      = { instance_class = "dms.r6i.large", multi_az = true, allocated_storage = 100, stream_retention_hours = 168, alarms = true }
    MissionCritical = { instance_class = "dms.r6i.large", multi_az = true, allocated_storage = 100, stream_retention_hours = 168, alarms = true }
  }
  env = local.environment_defaults[var.environment_type]

  base_name = "${var.name_prefix}-cdc-dms"

  instance_class    = coalesce(var.replication.instance_class, local.env.instance_class)
  multi_az          = coalesce(var.replication.multi_az, local.env.multi_az)
  allocated_storage = coalesce(var.replication.allocated_storage, local.env.allocated_storage)
  alarms_enabled    = var.enabled && coalesce(var.alarms.enabled, local.env.alarms)
  alarm_actions     = var.alarms.sns_topic_arn == "" ? [] : [var.alarms.sns_topic_arn]

  namespace              = coalesce(var.delivery.namespace, replace(var.name_prefix, "-", "_"))
  stream_retention_hours = coalesce(var.delivery.stream_retention_hours, local.env.stream_retention_hours)

  # DMS publishes task metrics under its resource identifier, so it is set to a predictable value
  task_resource_identifier = "${var.name_prefix}-cdc"

  # DMS reaches Kinesis through per-account hostnames since 3.6.1. The regional hostname is forced so a
  # VPC Kinesis endpoint's private DNS resolves it; through NAT it reaches the public endpoint (spike S2b)
  kinesis_endpoint_override = "KinesisEndpointOverride=https://kinesis.${local.region}.${local.dns_suffix}"

  ca_certificate_pem = coalesce(var.replication.ca_certificate_pem, file("${path.module}/certs/rds-global-bundle.pem"))

  # Selection rules (FR-019): whole schemas, single tables, or everything except the pipeline's own schemas
  selection_targets = var.tables.all ? [{ schema = "%", table = "%" }] : concat(
    [for s in var.tables.schemas : { schema = s, table = "%" }],
    [for t in var.tables.tables : { schema = split(".", t)[0], table = split(".", t)[1] }],
  )
  excluded_schemas = [var.source_database.heartbeat_schema, "debezium_cdc"]

  table_mappings = {
    rules = concat(
      [for i, t in local.selection_targets : {
        "rule-type"      = "selection"
        "rule-id"        = tostring(i + 1)
        "rule-name"      = "include-${i + 1}"
        "rule-action"    = "include"
        "object-locator" = { "schema-name" = t.schema, "table-name" = t.table }
      }],
      [for i, s in local.excluded_schemas : {
        "rule-type"      = "selection"
        "rule-id"        = tostring(1000 + i)
        "rule-name"      = "exclude-${s}"
        "rule-action"    = "exclude"
        "object-locator" = { "schema-name" = s, "table-name" = "%" }
      }],
    )
  }

  task_settings = {
    TargetMetadata = {
      # Kinesis targets require transactional apply
      BatchApplyEnabled  = false
      SupportLobs        = true
      FullLobMode        = false
      LimitedSizeLobMode = true
      LobMaxSize         = 32
    }
    FullLoadSettings = {
      TargetTablePrepMode = "DO_NOTHING"
    }
    ErrorBehavior = {
      # A new database often has no tables in the captured schemas yet; tables created later are
      # captured without a pipeline change (FR-017)
      FailOnNoTablesCaptured = false
    }
    BeforeImageSettings = {
      EnableBeforeImage = true
      FieldName         = "before_image"
      ColumnFilter      = var.replication.before_image_columns
    }
    Logging = {
      EnableLogging = true
      LogComponents = [
        for c in ["SOURCE_UNLOAD", "SOURCE_CAPTURE", "TARGET_LOAD", "TARGET_APPLY", "TASK_MANAGER"] : {
          Id       = c
          Severity = "LOGGER_SEVERITY_DEFAULT"
        }
      ]
    }
  }

  data_tags = merge(var.tags, var.data_tags)
}
