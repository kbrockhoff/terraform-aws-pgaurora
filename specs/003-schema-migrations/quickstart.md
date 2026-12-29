# Quickstart: GitOps Database Schema Migrations

**Feature**: `003-schema-migrations` | **Date**: 2026-12-29 | **Plan**: [plan.md](./plan.md)

This guide provisions the migration submodule for one environment and wires one application repository to
it. Repeat steps 2 and 3 for each environment (Development, UAT, Production). It contains no IaC code; the
code comes from `/iac.implement`, in `examples/schema-migrations`.

## 1. Prerequisites

- **Tools**:
  - Terraform >= 1.11;
  - AWS CLI v2;
  - `gh` CLI (optional);
  - Docker, only for running `make test-runner` locally.
- **AWS**:
  - an account per environment, or one shared account, with a cluster from this module already applied;
  - the GitHub OIDC identity provider (`token.actions.githubusercontent.com`) already present, for
    example from `terraform-aws-cicdrole`;
  - a deployer role with the `modules/deployer` policy, applied with `schema_migrations_enabled = true`.
- **Network**: the cluster's private subnets reach S3, ECR (API and DKR), CloudWatch Logs and STS on 443,
  through VPC endpoints or NAT.
  - The first pull of each new runner image tag may need internet egress even with ECR endpoints.
  - Without NAT, plan one controlled pull per new release.
- **GitHub**:
  - the application repository with migrations under `db/migrations/`
    (`V<version>__<description>.sql`, `R__<name>.sql`, optional `<file>.sql.conf`);
  - organization settings allow public reusable workflows;
  - environments `development`, `uat` and `production` exist. `production` (and `uat` if wanted) has
    required reviewers with "prevent self-review" on.
- **State backend**: the consumer's existing backend, one state per environment. Nothing new is needed.

## 2. Prepare the cluster (root module)

1. Add an app user named `schema_migrator` to the cluster's `users_config.app_users` with these settings:
   - `auth = "iam"`;
   - `access = "read_write"`;
   - `schemas` listing `schema_migrations` plus every schema the migrations manage.
2. Every other user who needs to read or write the managed schemas keeps its own entry with the same
   schemas. The setup gives them default privileges on objects that `schema_migrator` creates.
3. If the database already has objects in those schemas owned by another role, add a one-time
   ownership change to `setup_config.additional_sql_statements`. The README gives the statement.
4. Run `terraform plan`. Expect only the new role, its grants and default privileges, and no change to the
   cluster.
5. Run `terraform apply`, and confirm in the setup output that `schema_migrator` exists.

## 3. Provision the submodule

1. Add the submodule next to the cluster. Pass in the cluster outputs:
   - `cluster_id`, `writer_endpoint`, `port` and `database_name`;
   - `security_group_id`, `subnet_ids` and `vpc_id`;
   - `kms_key_arn`;
   - `alarm_topic_arn`;
   - `app_user_connect_arns["schema_migrator"]`.

   Set `instance_name`, `environment_type` and `managed_schemas`. Set `pipeline_identity`:
   - the OIDC provider ARN;
   - this environment's subjects only, for example `repo:<org>/<app>:environment:production` for
     production, or `repo:<org>/<app>:pull_request` plus `repo:<org>/<app>:environment:development` for
     development.
2. `terraform init`, then `terraform validate`.
3. `terraform plan`. Check:
   - the resources: ECS cluster, task definition, SG and ingress rule, bucket, roles, parameter, log group
     and pull-through cache rule (plus an alarm in Production or MissionCritical);
   - the `monthly_cost_estimate` output is under USD 2;
   - no SQL or credentials appear in the plan.
4. `terraform apply`.
5. Record the outputs `pipeline_role_arn` and `config_parameter_name`.

## 4. Wire the application repository

1. In each GitHub environment, add the variables `MIGRATIONS_ROLE_ARN` and `MIGRATIONS_CONFIG_PARAMETER`
   with that environment's outputs, plus `AWS_REGION`. These are variables, not secrets.
2. Copy `examples/schema-migrations/caller-workflow.yml` into `.github/workflows/`. Pin `uses:` to the same
   module release tag that the Terraform `source` uses.
3. Open a PR that adds `V1__init.sql`. Expected:
   - the check runs `plan` and `validate` against Development;
   - the PR comment lists `V1` as pending and validated;
   - no change in the database (`flyway_schema_history` has no `V1` row).
4. Merge. Expected:
   - Development applies, then UAT;
   - Production waits for a reviewer, then applies;
   - each job summary shows the version going from none to 1.
5. **Verify the approval gate** (research §1.9). Confirm that the production job paused for approval and
   that the approver was not the PR author.

## 5. Validate

| Check | How | Expected |
|---|---|---|
| History and traceability | Query `schema_migrations.flyway_schema_history` and `migration_runs` | One row per version. Each run row has the commit, run URL and actor. |
| Edited file rejected | Change `V1__init.sql` in a PR | Validate fails with a checksum mismatch, and nothing runs |
| Lock | Start two manual runs (`workflow_dispatch` in the example caller, mode `plan-apply`) at once | One applies. The other queues on the workflow concurrency group, or times out with `lock_timeout`. |
| Lock budget | Hold `LOCK TABLE … IN ACCESS EXCLUSIVE MODE` in a session, then apply an `ALTER` | Fails after `lock_timeout` with SQLSTATE `55P03`. App queries are not blocked past the limit. |
| Destructive gate (UAT, Production) | PR with `ALTER TABLE … DROP COLUMN` | Plan lists it. Apply is blocked (exit 5) until the file has `-- pgaurora:allow-destructive <reason>`. |
| Concurrent index | `V3__idx.sql` with `CREATE INDEX CONCURRENTLY` + `V3__idx.sql.conf` (`executeInTransaction=false`) | Applies. Validate reports it as `not_validated`. |
| Bundle integrity | Re-run the task by hand with a wrong `BUNDLE_SHA256` | `bundle_rejected`, exit 4 |
| Trust scope | From another repository, or a non-tag ref of the workflow | `AssumeRoleWithWebIdentity` is denied |
| Failure alarm | Apply a migration with a syntax error in Production | Alarm `…-migrate-failed` goes to ALARM and notifies the topic |
| Drift | `ALTER TABLE` by hand, then run mode `drift` | Exit 6, with a diff in `summary.md` |
| Removal | `terraform destroy` on the submodule (test environment) | Schema and both history tables remain |
| Timing | Workflow timestamps | First statement within 3 minutes of `RunTask` |

## 6. Rollback

- **A bad migration that has not reached Production**: write a forward fix (`V<n+1>__revert_….sql`) and
  merge. Do not delete or edit the applied file.
- **A bad migration in Production that a forward fix can undo**: same as above. It goes through the
  approval gate like any change.
- **Data loss, or a change that cannot be reversed**:
  1. Point-in-time restore the cluster to just before the run's `started_at`, as a new cluster, following
     the root README restore runbook.
  2. Stop the bad migration from running again. The restored history predates it, so the next `apply`
     would treat it as pending and repeat the damage. In a reviewed pull request, replace its statements
     with a no-op (`SELECT 1;`) under the same version, or remove it and give the fix a later version.
  3. Point the schema-migrations submodule's `database` input at the restored cluster and apply it, so
     runs target the restored cluster and not the old one.
  4. Run `plan` and check the pending list, then validate the data and switch the application over.
  5. The restored database carries its own history, so later runs continue from there.
- **A failed `CREATE INDEX CONCURRENTLY`**: Flyway refuses later runs while the failed history row
  exists, so a forward migration cannot clean it up. Drop the invalid index by hand
  (`DROP INDEX CONCURRENTLY IF EXISTS <name>`), run `mode: repair` (manual workflow run, approval gate) to
  remove the failed row, then run `apply` again.
- **Deliberate change to an applied file** (comment or whitespace): run the workflow with `mode: repair`
  through the environment's approval gate. The run row records it.
- **A bad runner release**: pin `runner.image_uri` to the previous release's digest (in the previous
  release's `locals.tf`) and apply, or roll back the module version.
- **Removing the capability**: `terraform destroy` the submodule. Empty the bucket first in Enhanced tiers.
  Remove `schema_migrator` from `users_config` only after reassigning its objects, because PostgreSQL
  refuses to drop a role that owns objects.

## 7. Troubleshooting Pointers

| Symptom | Likely cause |
|---|---|
| `CannotPullContainerError` | No egress for the first image pull, or the pull-through prefix does not match the creation template |
| `PAM authentication failed` / `password authentication failed for user "schema_migrator"` | The user is missing `rds_iam` (root apply not run), the task role lacks `rds-db:connect`, or the connect ARN is for another cluster's resource ID |
| `AccessDenied` on `AssumeRoleWithWebIdentity` | The subject does not match (wrong environment name), or `job_workflow_ref` is not a `v*` tag |
| `must be owner of table …` | An object was created by another role. Reassign its ownership to `schema_migrator`. |
| `canceling statement due to lock timeout` | App traffic holds a conflicting lock. Retry, or split the migration. |
| Validate passes but apply fails | Non-transactional file (`not_validated`), or a data-dependent failure such as a constraint on production data |
| Workflow times out but the task is still running | Long migration. Raise `execution.run_timeout` and the workflow's `timeout-minutes` together. |
