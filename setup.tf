# ----
# Initial SQL setup through the RDS Data API (FR-016 - FR-018). No bastion host, no network path
# from the runner to the database, and nothing written to disk. Requires AWS CLI v2 and a POSIX shell.
# ----

locals {
  setup_master_username = var.enabled ? aws_rds_cluster.main[0].master_username : "postgres"

  # Roles to create: every user, plus the alternate "_clone" role of each password user
  setup_roles = concat(
    [for name in sort(keys(merge(var.users_config.app_users, var.users_config.human_users))) : { name = name, member_of = null }],
    [for name in sort(keys(local.password_users)) : { name = "${name}_clone", member_of = name }],
  )

  # All users and their effective access and schemas
  setup_users = merge(
    { for k, v in var.users_config.app_users : k => { access = v.access, schemas = v.schemas } },
    { for k, v in var.users_config.human_users : k => { access = v.access, schemas = v.schemas } },
  )

  # Read-write roles that create objects; the master needs membership to set their default privileges
  read_write_users = sort([for k, v in local.setup_users : k if v.access == "read_write"])
  owner_roles = concat(
    local.read_write_users,
    [for name in local.read_write_users : "${name}_clone" if contains(keys(local.password_users), name)],
  )

  setup_schemas = sort(distinct(concat(
    flatten([for v in values(local.setup_users) : v.schemas]),
    compact([for e in local.all_extensions : e.schema]),
  )))

  # Roles whose new objects are covered by default privileges, per schema
  schema_creators = {
    for s in local.setup_schemas : s => join(", ", [
      for r in concat([local.setup_master_username], local.owner_roles) : "\"${r}\""
      if r == local.setup_master_username || contains(try(local.setup_users[trimsuffix(r, "_clone")].schemas, []), s)
    ])
  }

  setup_grants = flatten([
    for name in sort(keys(local.setup_users)) : [
      for s in local.setup_users[name].schemas : {
        user     = name
        schema   = s
        access   = local.setup_users[name].access
        creators = local.schema_creators[s]
      }
    ]
  ])

  setup_sql = templatefile("${path.module}/templates/setup.sql.tftpl", {
    master_username       = local.setup_master_username
    audit_logging         = var.compliance_config.audit_logging_enabled
    database              = local.setup_database
    schemas               = local.setup_schemas
    extensions            = local.all_extensions
    roles                 = local.setup_roles
    iam_roles             = sort(keys(local.iam_users))
    owner_roles           = local.owner_roles
    grant_users           = sort(keys(local.setup_users))
    grants                = local.setup_grants
    additional_statements = var.setup_config.additional_sql_statements
  })

  setup_statements = compact([for s in split("\n--;;\n", "\n${local.setup_sql}") : trimspace(s)])
}

resource "terraform_data" "setup" {
  count = local.setup_requested ? 1 : 0

  # Runs again only when the statements change or the cluster is replaced
  triggers_replace = [
    sha256(join("\n", local.setup_statements)),
    aws_rds_cluster.main[0].cluster_resource_id,
  ]

  # Recorded so plans and tests can show exactly what will run; contains no credentials
  input = {
    database   = local.setup_database
    statements = local.setup_statements
  }

  provisioner "local-exec" {
    command = "sh '${path.module}/templates/run-setup.sh'"
    environment = {
      CLUSTER_ARN = aws_rds_cluster.main[0].arn
      SECRET_ARN  = aws_rds_cluster.main[0].master_user_secret[0].secret_arn
      DATABASE    = local.setup_database
      REGION      = local.region
      STATEMENTS  = join("\n", [for s in local.setup_statements : base64encode(s)])
    }
  }

  depends_on = [
    aws_rds_cluster_instance.main,
  ]
}
