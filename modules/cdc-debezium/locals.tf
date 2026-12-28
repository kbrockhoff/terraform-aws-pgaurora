data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

data "aws_subnet" "this" {
  for_each = var.enabled ? toset(var.network.subnet_ids) : toset([])

  id = each.value
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = data.aws_region.current.region
  dns_suffix = data.aws_partition.current.dns_suffix

  # Defaults per environment type (specs/002-cdc-streaming/plan.md, Compute Resources)
  environment_defaults = {
    None            = { cpu = 1024, memory = 2048, container_insights = false, stream_retention_hours = 24, alarms = false, enhanced = false }
    Ephemeral       = { cpu = 512, memory = 1024, container_insights = false, stream_retention_hours = 24, alarms = false, enhanced = false }
    Development     = { cpu = 512, memory = 1024, container_insights = false, stream_retention_hours = 24, alarms = false, enhanced = false }
    Testing         = { cpu = 512, memory = 1024, container_insights = false, stream_retention_hours = 24, alarms = false, enhanced = false }
    UAT             = { cpu = 1024, memory = 2048, container_insights = false, stream_retention_hours = 168, alarms = false, enhanced = true }
    Production      = { cpu = 1024, memory = 2048, container_insights = true, stream_retention_hours = 168, alarms = true, enhanced = true }
    MissionCritical = { cpu = 2048, memory = 4096, container_insights = true, stream_retention_hours = 168, alarms = true, enhanced = true }
  }
  env = local.environment_defaults[var.environment_type]

  base_name      = "${var.name_prefix}-cdc-debezium"
  log_group_name = "/aws/cdc/${var.name_prefix}/debezium"

  # Pinned upstream image (spike S3, 2026-12-28): the multi-architecture index of
  # quay.io/debezium/server:3.8.0.Final, which has linux/amd64 and linux/arm64 images
  pinned_image_tag    = "3.8.0.Final"
  pinned_image_digest = "sha256:84565bef40551caa68b4b595085243514b47d02e7ed045156a054bdcceb6f005"
  image_tag           = coalesce(var.engine.image_tag, local.pinned_image_tag)
  image_digest        = var.engine.image_tag == null ? coalesce(var.engine.image_digest, local.pinned_image_digest) : var.engine.image_digest

  repository_prefix = coalesce(var.image.repository_prefix, "${var.name_prefix}-quay")
  image_uri = join("", [
    "${local.account_id}.dkr.ecr.${local.region}.${local.dns_suffix}/${local.repository_prefix}/debezium/server:${local.image_tag}",
    local.image_digest == null ? "" : "@${local.image_digest}",
  ])

  cpu                = coalesce(var.engine.cpu, local.env.cpu)
  memory             = coalesce(var.engine.memory, local.env.memory)
  container_insights = local.env.container_insights
  alarms_enabled     = var.enabled && coalesce(var.alarms.enabled, local.env.alarms)
  alarm_actions      = var.alarms.sns_topic_arn == "" ? [] : [var.alarms.sns_topic_arn]

  namespace              = coalesce(var.delivery.namespace, replace(var.name_prefix, "-", "_"))
  stream_retention_hours = coalesce(var.delivery.stream_retention_hours, local.env.stream_retention_hours)

  # PostgreSQL identifiers cannot contain hyphens
  identifier_prefix = replace(var.name_prefix, "-", "_")
  slot_name         = "${local.identifier_prefix}_debezium"
  offsets_table     = "debezium_offsets"

  create_s3_gateway_endpoint = var.enabled && coalesce(var.network.create_s3_gateway_endpoint, var.network.create_vpc_endpoints)
  availability_zones         = distinct([for s in data.aws_subnet.this : s.availability_zone])

  # The publication limits streaming, but the snapshot reads whatever matches these filters, so they
  # follow the same selection. Debezium matches each regular expression against the whole schema.table.
  table_include_list = var.tables.all ? "" : join(",", concat(
    [for s in var.tables.schemas : "${s}\\..*"],
    [for t in var.tables.tables : replace(t, ".", "\\.")],
  ))

  jdbc_url = "jdbc:postgresql://${var.source_database.writer_endpoint}:${var.source_database.port}/${var.source_database.database_name}?sslmode=require&currentSchema=${var.source_database.offsets_schema}"

  # Debezium Server reads its configuration from environment variables: debezium.a.b becomes
  # DEBEZIUM_A_B. Credentials are injected from the secret, never set here.
  managed_environment = {
    # Kinesis sink: the stream name is the record's destination, set by the route transform
    DEBEZIUM_SINK_TYPE           = "kinesis"
    DEBEZIUM_SINK_KINESIS_REGION = local.region
    # Partition key for tables without a primary key
    DEBEZIUM_SINK_KINESIS_NULL_KEY = "keyless"

    DEBEZIUM_SOURCE_CONNECTOR_CLASS             = "io.debezium.connector.postgresql.PostgresConnector"
    DEBEZIUM_SOURCE_DATABASE_HOSTNAME           = var.source_database.writer_endpoint
    DEBEZIUM_SOURCE_DATABASE_PORT               = tostring(var.source_database.port)
    DEBEZIUM_SOURCE_DATABASE_DBNAME             = var.source_database.database_name
    DEBEZIUM_SOURCE_DATABASE_SSLMODE            = "require"
    DEBEZIUM_SOURCE_PLUGIN_NAME                 = "pgoutput"
    DEBEZIUM_SOURCE_PUBLICATION_NAME            = var.source_database.publication_name
    DEBEZIUM_SOURCE_PUBLICATION_AUTOCREATE_MODE = "disabled"
    DEBEZIUM_SOURCE_SLOT_NAME                   = local.slot_name
    DEBEZIUM_SOURCE_SNAPSHOT_MODE               = var.engine.initial_snapshot ? "initial" : "no_data"
    DEBEZIUM_SOURCE_TOPIC_PREFIX                = local.identifier_prefix
    DEBEZIUM_SOURCE_SCHEMA_EXCLUDE_LIST         = "${var.source_database.offsets_schema},dms_cdc"
    DEBEZIUM_SOURCE_DECIMAL_HANDLING_MODE       = "string"
    DEBEZIUM_SOURCE_TOMBSTONES_ON_DELETE        = "false"
    DEBEZIUM_SOURCE_HEARTBEAT_INTERVAL_MS       = tostring(var.engine.heartbeat_interval_ms)

    # Offsets in the source database, so a replaced task resumes where it stopped
    DEBEZIUM_SOURCE_OFFSET_STORAGE                     = "io.debezium.storage.jdbc.offset.JdbcOffsetBackingStore"
    DEBEZIUM_SOURCE_OFFSET_STORAGE_JDBC_CONNECTION_URL = local.jdbc_url
    DEBEZIUM_SOURCE_OFFSET_STORAGE_JDBC_TABLE_NAME     = local.offsets_table
    DEBEZIUM_SOURCE_OFFSET_FLUSH_INTERVAL_MS           = "10000"

    # Plain JSON envelopes (before, after, source, op, ts_ms)
    DEBEZIUM_FORMAT_KEY                  = "json"
    DEBEZIUM_FORMAT_KEY_SCHEMAS_ENABLE   = "false"
    DEBEZIUM_FORMAT_VALUE                = "json"
    DEBEZIUM_FORMAT_VALUE_SCHEMAS_ENABLE = "false"

    # Drop heartbeat records, send every table to the one stream, and render ts_ms as an ISO 8601
    # timestamp for the TIME_HOUR partition
    DEBEZIUM_PREDICATES                              = "heartbeat"
    DEBEZIUM_PREDICATES_HEARTBEAT_TYPE               = "org.apache.kafka.connect.transforms.predicates.TopicNameMatches"
    DEBEZIUM_PREDICATES_HEARTBEAT_PATTERN            = "__debezium-heartbeat.*"
    DEBEZIUM_TRANSFORMS                              = "skip,route,ts"
    DEBEZIUM_TRANSFORMS_SKIP_TYPE                    = "org.apache.kafka.connect.transforms.Filter"
    DEBEZIUM_TRANSFORMS_SKIP_PREDICATE               = "heartbeat"
    DEBEZIUM_TRANSFORMS_ROUTE_TYPE                   = "io.debezium.transforms.ByLogicalTableRouter"
    DEBEZIUM_TRANSFORMS_ROUTE_TOPIC_REGEX            = ".*"
    DEBEZIUM_TRANSFORMS_ROUTE_TOPIC_REPLACEMENT      = module.delivery.stream_name
    DEBEZIUM_TRANSFORMS_ROUTE_KEY_ENFORCE_UNIQUENESS = "false"
    DEBEZIUM_TRANSFORMS_TS_TYPE                      = "org.apache.kafka.connect.transforms.TimestampConverter$Value"
    DEBEZIUM_TRANSFORMS_TS_FIELD                     = "ts_ms"
    DEBEZIUM_TRANSFORMS_TS_TARGET_TYPE               = "string"
    DEBEZIUM_TRANSFORMS_TS_FORMAT                    = "yyyy-MM-dd'T'HH:mm:ss.SSSXXX"

    QUARKUS_LOG_CONSOLE_JSON = "true"
  }

  extra_environment = {
    for k, v in var.engine.extra_properties : "DEBEZIUM_SOURCE_${upper(replace(k, ".", "_"))}" => v
  }

  container_environment = [
    for k, v in merge(
      local.extra_environment,
      local.managed_environment,
      local.table_include_list == "" ? {} : { DEBEZIUM_SOURCE_TABLE_INCLUDE_LIST = local.table_include_list },
    ) : { name = k, value = v }
  ]

  # Both connections use the replication user; the alternating-users rotator keeps the previous
  # credential valid for a full rotation period, and the scheduled redeploy picks up the new one
  container_secrets = [
    for name, key in {
      DEBEZIUM_SOURCE_DATABASE_USER                           = "username"
      DEBEZIUM_SOURCE_DATABASE_PASSWORD                       = "password"
      DEBEZIUM_SOURCE_OFFSET_STORAGE_JDBC_CONNECTION_USER     = "username"
      DEBEZIUM_SOURCE_OFFSET_STORAGE_JDBC_CONNECTION_PASSWORD = "password"
    } : { name = name, valueFrom = "${var.source_database.secret_arn}:${key}::" }
  ]
}
