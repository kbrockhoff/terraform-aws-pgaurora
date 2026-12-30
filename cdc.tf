# ----
# Change data capture (FR-001 - FR-012). The cluster is prepared for logical replication in every mode
# but "none"; the dms and debezium modes add a pipeline submodule writing to an S3 Tables streaming table.
# ----

locals {
  cdc_mode     = var.cdc_config.mode
  cdc_enabled  = var.enabled && local.cdc_mode != "none"
  cdc_pipeline = local.cdc_enabled && contains(["dms", "debezium"], local.cdc_mode) ? local.cdc_mode : null

  # Identifiers derived from name_prefix: PostgreSQL publication and slot names cannot contain hyphens
  cdc_identifier_prefix = replace(local.name_prefix, "-", "_")
  cdc_publication_name  = "${local.cdc_identifier_prefix}_cdc"
  cdc_username          = "cdc_replicator"

  # Captured schemas: listed schemas plus the schemas of listed tables. The replicator reads them all.
  cdc_tables  = var.cdc_config.tables
  cdc_schemas = sort(distinct(concat(local.cdc_tables.schemas, [for t in local.cdc_tables.tables : split(".", t)[0]])))

  # Internal password user, rotated with the alternating-users strategy like any other (FR-007)
  cdc_app_users = local.cdc_enabled ? {
    (local.cdc_username) = { access = "read_only", auth = "password", schemas = local.cdc_schemas }
  } : {}

  # Database-side settings (FR-009)
  cdc_wal_keep_size_gb = coalesce(var.cdc_config.wal_keep_size_gb, local.cdc_env.wal_keep_size_gb)
  cdc_wal_keep_size_mb = local.cdc_wal_keep_size_gb * 1024

  # Pipeline settings
  cdc_stream_retention_hours = coalesce(var.cdc_config.stream_retention_hours, local.cdc_env.stream_retention_hours)
  cdc_namespace              = coalesce(var.cdc_config.namespace, local.cdc_identifier_prefix)
  cdc_table_name             = coalesce(var.cdc_config.table_name, "cdc_raw_${local.cdc_mode}")
  cdc_large_size             = contains(["128G", "256G"], local.size_category)
  cdc_dms_instance_class = coalesce(
    var.cdc_config.dms.instance_class,
    local.cdc_env.dms_class_family == "t3" ? "dms.t3.small" : "dms.${local.cdc_env.dms_class_family}.${local.cdc_large_size ? "xlarge" : "large"}",
  )
  cdc_dms_multi_az       = coalesce(var.cdc_config.dms.multi_az, local.cdc_env.dms_multi_az)
  cdc_debezium_cpu       = coalesce(var.cdc_config.debezium.cpu, local.cdc_env.debezium_cpu)
  cdc_debezium_memory    = coalesce(var.cdc_config.debezium.memory, local.cdc_env.debezium_memory)
  cdc_alarms_enabled     = local.cdc_enabled && local.effective_alarms_enabled
  cdc_table_bucket_parts = local.cdc_pipeline == null ? [] : split(":", var.cdc_config.table_bucket_arn)
}

locals {
  cdc_secret_arn = local.cdc_enabled ? aws_secretsmanager_secret.password_user[local.cdc_username].arn : ""

  cdc_source_database = local.cdc_pipeline == null ? null : {
    cluster_arn               = aws_rds_cluster.main[0].arn
    master_secret_arn         = aws_rds_cluster.main[0].master_user_secret[0].secret_arn
    writer_endpoint           = aws_rds_cluster.main[0].endpoint
    port                      = local.db_port
    database_name             = local.setup_database
    cluster_security_group_id = aws_security_group.cluster[0].id
    secret_arn                = local.cdc_secret_arn
  }

  cdc_network = {
    vpc_id     = local.vpc_id
    subnet_ids = local.client_subnet_ids
  }

  cdc_delivery = {
    namespace                 = local.cdc_namespace
    table_name                = local.cdc_table_name
    data_freshness_seconds    = var.cdc_config.data_freshness_seconds
    stream_retention_hours    = local.cdc_stream_retention_hours
    subscriber_principal_arns = var.cdc_config.subscriber_principal_arns
    remove_table_on_destroy   = var.cdc_config.remove_tables_on_destroy
  }

  # Only the producers wait on this: the setup SQL, the first rotation of the replication secret and
  # the cluster ingress rule for the pipeline (DMS will not start a task whose last connection test
  # failed). A module-level depends_on would defer every data source in the submodules whenever
  # setup or rotation has a pending change, and plan their roles and the delivery channel as changed
  # or replaced (pgaurora-s85r).
  cdc_source_ready = join(",", concat(
    terraform_data.setup[*].id,
    [for k, r in aws_secretsmanager_secret_rotation.password_user : r.id if k == local.cdc_username],
    aws_vpc_security_group_ingress_rule.cdc_from_pipeline[*].id,
  ))

  cdc_alarms = {
    enabled       = local.cdc_alarms_enabled
    sns_topic_arn = local.alarm_sns_topic_arn
  }

  # Services that publish pipeline events to the module's alarm topic
  cdc_event_publishers = local.cdc_pipeline == "dms" ? ["dms.${local.dns_suffix}"] : (
    local.cdc_pipeline == "debezium" ? ["events.${local.dns_suffix}"] : []
  )
}

module "cdc_dms" {
  source = "./modules/cdc-dms"
  count  = local.cdc_pipeline == "dms" ? 1 : 0

  name_prefix      = local.name_prefix
  environment_type = var.environment_type
  tags             = local.common_tags
  data_tags        = var.data_tags

  source_database  = merge(local.cdc_source_database, { heartbeat_schema = "dms_cdc" })
  network          = local.cdc_network
  networktags_name = var.networktags_name
  kms_key_arn      = local.kms_key_id
  # The root owns the cluster ingress rule (aws_vpc_security_group_ingress_rule.cdc_from_pipeline)
  cluster_ingress = false

  table_bucket_arn      = var.cdc_config.table_bucket_arn
  table_writer_role_arn = var.cdc_config.table_writer_role_arn
  tables                = local.cdc_tables
  delivery              = local.cdc_delivery

  replication = {
    instance_class           = local.cdc_dms_instance_class
    multi_az                 = local.cdc_dms_multi_az
    initial_snapshot         = var.cdc_config.initial_snapshot
    create_dms_service_roles = var.cdc_config.dms.create_dms_service_roles
  }

  alarms             = local.cdc_alarms
  log_retention_days = local.effective_log_retention_days

  # The heartbeat schema and the replication grant must exist before the task starts
  source_ready = local.cdc_source_ready
}

module "cdc_debezium" {
  source = "./modules/cdc-debezium"
  count  = local.cdc_pipeline == "debezium" ? 1 : 0

  name_prefix      = local.name_prefix
  environment_type = var.environment_type
  tags             = local.common_tags
  data_tags        = var.data_tags

  source_database = merge(local.cdc_source_database, {
    publication_name = local.cdc_publication_name
    offsets_schema   = "debezium_cdc"
  })
  tables           = local.cdc_tables
  network          = local.cdc_network
  networktags_name = var.networktags_name
  kms_key_arn      = local.kms_key_id
  cluster_ingress  = false

  table_bucket_arn      = var.cdc_config.table_bucket_arn
  table_writer_role_arn = var.cdc_config.table_writer_role_arn
  delivery              = local.cdc_delivery

  engine = {
    image_tag        = var.cdc_config.debezium.image_tag
    image_digest     = var.cdc_config.debezium.image_digest
    cpu              = local.cdc_debezium_cpu
    memory           = local.cdc_debezium_memory
    initial_snapshot = var.cdc_config.initial_snapshot
  }

  image = {
    create_pull_through_cache_rule = var.cdc_config.debezium.create_pull_through_cache_rule
    repository_prefix              = var.cdc_config.debezium.image_repository_prefix
  }
  redeploy_schedule = var.cdc_config.debezium.redeploy_schedule

  alarms             = local.cdc_alarms
  log_retention_days = local.effective_log_retention_days

  # The publication, the offsets schema and the first rotated credential must exist first
  source_ready = local.cdc_source_ready
}

locals {
  # Indexed, not splatted: a splat depends on every submodule output, which would make the cluster ingress
  # rule (and through cdc_source_ready the producers) wait on the producers themselves
  cdc_pipeline_security_group_id = (
    local.cdc_pipeline == "dms" ? module.cdc_dms[0].security_group_id :
    local.cdc_pipeline == "debezium" ? module.cdc_debezium[0].security_group_id : ""
  )
  # Pipeline outputs from whichever submodule is active; null otherwise
  cdc_pipeline_outputs = {
    for k in ["stream_arn", "stream_name", "namespace", "table_name", "dlq_bucket_name", "log_group_name", "pipeline_id"] :
    k => try(one(concat([for m in module.cdc_dms : m[k]], [for m in module.cdc_debezium : m[k]])), null)
  }
}
