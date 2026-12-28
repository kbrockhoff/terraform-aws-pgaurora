# Mock providers: no AWS credentials or network access needed
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com", reverse_dns_prefix = "com.amazonaws" }
  }
  mock_data "aws_region" {
    defaults = { region = "us-east-1" }
  }
  mock_data "aws_vpc" {
    defaults = {
      cidr_block = "10.0.0.0/16"
      cidr_block_associations = [
        { association_id = "vpc-cidr-assoc-1", cidr_block = "10.0.0.0/16", state = "associated" },
        { association_id = "vpc-cidr-assoc-2", cidr_block = "100.64.0.0/16", state = "associated" },
      ]
    }
  }
  mock_data "aws_rds_engine_version" {
    defaults = { version_actual = "17.4", parameter_group_family = "aurora-postgresql17" }
  }
  mock_data "aws_rds_orderable_db_instance" {
    defaults = { instance_class = "db.r8g.large" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test-rds-monitoring" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:123456789012:test-alarms" }
  }
  mock_resource "aws_rds_cluster" {
    defaults = {
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }
}

mock_provider "aws" {
  alias = "pricing"
}

mock_provider "awscc" {}

# Three database subnets in three Availability Zones
override_data {
  target = data.aws_subnets.database
  values = { ids = ["subnet-a", "subnet-b", "subnet-c"] }
}

override_data {
  target = data.aws_subnet.database["subnet-a"]
  values = { availability_zone = "us-east-1a", vpc_id = "vpc-1" }
}

override_data {
  target = data.aws_subnet.database["subnet-b"]
  values = { availability_zone = "us-east-1b", vpc_id = "vpc-1" }
}

override_data {
  target = data.aws_subnet.database["subnet-c"]
  values = { availability_zone = "us-east-1c", vpc_id = "vpc-1" }
}

variables {
  name_prefix = "test"
}

run "no_setup_requested" {
  command = plan

  assert {
    condition     = length(terraform_data.setup) == 0 && !aws_rds_cluster.main[0].enable_http_endpoint
    error_message = "With no users, extensions or statements, no setup runs and the Data API stays off"
  }
}

run "data_api_without_setup" {
  command = plan
  variables {
    setup_config = { data_api_enabled = true }
  }
  assert {
    condition     = aws_rds_cluster.main[0].enable_http_endpoint && length(terraform_data.setup) == 0
    error_message = "data_api_enabled turns on the Data API without running setup"
  }
}

run "users_and_extensions" {
  command = plan

  variables {
    users_config = {
      app_users = {
        app_rw = {}
        app_ro = { access = "read_only", schemas = ["public", "reporting"] }
        legacy = { auth = "password" }
      }
      human_users = {
        analyst = {}
        dba     = { access = "read_write" }
      }
    }
    extensions = [
      { name = "pgvector" },
      { name = "postgis", schema = "gis" },
      { name = "pg_cron" },
    ]
    setup_config = {
      additional_sql_statements = ["CREATE TABLE IF NOT EXISTS public.app_meta (k text PRIMARY KEY, v text)"]
    }
  }

  override_resource {
    target          = aws_rds_cluster.main
    override_during = plan
    values = {
      master_username     = "postgres"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }

  assert {
    condition     = aws_rds_cluster.main[0].enable_http_endpoint
    error_message = "Setup needs the Data API"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "CREATE EXTENSION IF NOT EXISTS \"vector\";")
    error_message = "The pgvector alias must install the vector extension"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "CREATE EXTENSION IF NOT EXISTS \"postgis\" WITH SCHEMA \"gis\";")
    error_message = "An extension schema must be honored"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "CREATE SCHEMA IF NOT EXISTS \"reporting\";") && contains(terraform_data.setup[0].input.statements, "CREATE SCHEMA IF NOT EXISTS \"gis\";")
    error_message = "Every referenced schema must be created"
  }
  assert {
    condition     = anytrue([for s in terraform_data.setup[0].input.statements : strcontains(s, "CREATE ROLE \"legacy_clone\" LOGIN IN ROLE \"legacy\"")])
    error_message = "Password users must get a _clone role"
  }
  assert {
    condition     = !contains(terraform_data.setup[0].input.statements, "GRANT rds_iam TO \"legacy\";") && contains(terraform_data.setup[0].input.statements, "GRANT rds_iam TO \"app_rw\";")
    error_message = "rds_iam goes to IAM users only"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "REVOKE rds_iam FROM \"legacy\";") && !contains(terraform_data.setup[0].input.statements, "REVOKE rds_iam FROM \"app_rw\";")
    error_message = "Password users must lose rds_iam, which would take precedence over password authentication"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "REVOKE CREATE ON SCHEMA \"reporting\" FROM \"app_ro\";") && contains(terraform_data.setup[0].input.statements, "REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN ON ALL TABLES IN SCHEMA \"reporting\" FROM \"app_ro\";")
    error_message = "Read-only users must lose write privileges left from an earlier read-write setting"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "ALTER DEFAULT PRIVILEGES FOR ROLE \"postgres\" IN SCHEMA \"reporting\" REVOKE USAGE, UPDATE ON SEQUENCES FROM \"app_ro\";")
    error_message = "Read-only users must lose write default privileges"
  }
  assert {
    condition     = !contains(terraform_data.setup[0].input.statements, "REVOKE CREATE ON SCHEMA \"public\" FROM \"app_rw\";")
    error_message = "Read-write users keep their privileges"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "GRANT rds_iam TO \"analyst\";")
    error_message = "Human users log in with IAM"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "GRANT USAGE ON SCHEMA \"public\" TO \"analyst\";") && !contains(terraform_data.setup[0].input.statements, "GRANT USAGE, CREATE ON SCHEMA \"public\" TO \"analyst\";")
    error_message = "Human users default to read-only"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "GRANT USAGE, CREATE ON SCHEMA \"public\" TO \"dba\";")
    error_message = "A read-write human user gets read-write grants"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "ALTER DEFAULT PRIVILEGES FOR ROLE \"postgres\" IN SCHEMA \"reporting\" GRANT SELECT ON TABLES TO \"app_ro\";")
    error_message = "Default privileges must be set for each schema"
  }
  assert {
    condition = anytrue([
      for s in terraform_data.setup[0].input.statements :
      startswith(s, "ALTER DEFAULT PRIVILEGES FOR ROLE \"postgres\", \"app_rw\", \"dba\", \"legacy\", \"legacy_clone\" IN SCHEMA \"public\"")
    ])
    error_message = "Default privileges must cover objects created by read-write roles and clones"
  }
  assert {
    condition     = terraform_data.setup[0].input.statements[length(terraform_data.setup[0].input.statements) - 1] == "CREATE TABLE IF NOT EXISTS public.app_meta (k text PRIMARY KEY, v text)"
    error_message = "Additional statements run last"
  }
  assert {
    condition     = contains([for p in aws_rds_cluster_parameter_group.main[0].parameter : p.name], "cron.database_name")
    error_message = "pg_cron needs cron.database_name"
  }
  assert {
    condition     = one([for p in aws_rds_cluster_parameter_group.main[0].parameter : p.value if p.name == "shared_preload_libraries"]) == "pg_stat_statements,pg_cron"
    error_message = "pg_cron must be preloaded alongside pg_stat_statements"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.password_user) == 1 && length(aws_secretsmanager_secret_rotation.password_user) == 1
    error_message = "One password user gets one secret and one rotation"
  }
  assert {
    condition     = aws_secretsmanager_secret_version.password_user_seed["legacy"].secret_string_wo == null && aws_secretsmanager_secret_version.password_user_seed["legacy"].secret_string == null
    error_message = "The password seed must be write-only and never appear in the plan or state"
  }
  assert {
    condition     = !anytrue([for s in terraform_data.setup[0].input.statements : strcontains(upper(s), "PASSWORD")])
    error_message = "Setup SQL must not contain passwords"
  }
  assert {
    condition     = aws_secretsmanager_secret.password_user["legacy"].name == "test/users/legacy"
    error_message = "Password secrets are named <name_prefix>/users/<name>"
  }
  assert {
    condition     = output.app_user_connect_arns["app_rw"] == "arn:aws:rds-db:us-east-1:123456789012:dbuser:cluster-ABCDEFGHIJKLMNOP/app_rw" && !contains(keys(output.app_user_connect_arns), "legacy")
    error_message = "IAM app users get connect ARNs; password users do not"
  }
}

run "audit_logging" {
  command = plan

  variables {
    compliance_config = { audit_logging_enabled = true }
  }

  override_resource {
    target          = aws_rds_cluster.main
    override_during = plan
    values = {
      master_username     = "postgres"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }

  assert {
    condition     = one([for p in aws_rds_cluster_parameter_group.main[0].parameter : p.value if p.name == "shared_preload_libraries"]) == "pg_stat_statements,pgaudit"
    error_message = "Audit logging must preload pgaudit"
  }
  assert {
    condition     = one([for p in aws_rds_cluster_parameter_group.main[0].parameter : p.value if p.name == "pgaudit.log"]) == "ddl,role"
    error_message = "pgaudit.log must be ddl,role"
  }
  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "CREATE EXTENSION IF NOT EXISTS \"pgaudit\";")
    error_message = "Audit logging must install pgaudit"
  }
  assert {
    condition     = contains(aws_rds_cluster.main[0].enabled_cloudwatch_logs_exports, "postgresql")
    error_message = "The postgresql log must be exported"
  }
}

run "force_ssl_cannot_be_overridden" {
  command = plan

  variables {
    cluster_config = {
      cluster_parameters = [{ name = "rds.force_ssl", value = "0" }]
    }
  }

  assert {
    condition     = one([for p in aws_rds_cluster_parameter_group.main[0].parameter : p.value if p.name == "rds.force_ssl"]) == "1"
    error_message = "rds.force_ssl must stay 1"
  }
}

run "declared_clone_suffix_user" {
  command = plan

  variables {
    users_config = {
      app_users = {
        report_clone = { schemas = ["reporting"] }
        viewer       = { access = "read_only", schemas = ["reporting"] }
      }
    }
  }

  override_resource {
    target          = aws_rds_cluster.main
    override_during = plan
    values = {
      master_username     = "postgres"
      cluster_resource_id = "cluster-ABCDEFGHIJKLMNOP"
      arn                 = "arn:aws:rds:us-east-1:123456789012:cluster:test"
      master_user_secret  = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1", kms_key_id = "k", secret_status = "active" }]
    }
  }

  assert {
    condition     = contains(terraform_data.setup[0].input.statements, "ALTER DEFAULT PRIVILEGES FOR ROLE \"postgres\", \"report_clone\" IN SCHEMA \"reporting\" GRANT SELECT ON TABLES TO \"viewer\";")
    error_message = "A declared user whose name ends in _clone must be resolved by its exact name"
  }
}
