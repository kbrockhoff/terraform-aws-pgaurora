# Infrastructure Specification: GitOps Database Schema Migrations

**Spec ID**: `003-schema-migrations`
**Created**: 2026-12-29
**Status**: Draft
**Input**: User description: "gitops-based database schema migration functionality implemented in a submodule
with possibly also a github shared workflow"

## Executive Summary *(mandatory)*

This specification adds GitOps schema migrations to the PostgreSQL-compatible cluster module defined in
`001-aurora-postgresql-cluster`. Application teams keep their database schema changes as files in a git
repository. A merge to the branch for an environment applies those changes to that environment's database,
in order, exactly once, with a record of what ran, when, and from which commit.

The capability has two parts:

| Part | What it provides | Who uses it |
|------|------------------|-------------|
| **Migration submodule** | An opt-in submodule that provisions everything needed to run migrations against one database of one cluster: a dedicated migration database role, a migration runner, a short-lived pipeline identity, encrypted storage for migration bundles, run logs and failure notifications. | The platform team, in the same stack as the cluster. |
| **Shared CI workflow** | A reusable, versioned CI workflow that application repositories call. On a pull request it reports which migrations are pending and checks that they apply cleanly. On merge it applies them. | Application teams, in their own repositories. |

The cluster module itself does not change behavior when the submodule is not used. The existing one-time
SQL setup (`setup_config`) remains the place for bootstrap work (roles, extensions, grants). Migrations own
the application schemas from then on.

## Problem Statement *(mandatory)*

### Current State

- The module's initial SQL setup runs a fixed list of statements on apply. The statements are stored in
  plan output, must be safe to run more than once, have no ordering or history, and run with the master
  role. That suits bootstrap work, not the ongoing evolution of an application schema.
- Teams therefore change schemas in ad hoc ways: migrations run when the application starts, using the
  application's own read-write credentials; or an engineer runs scripts from a laptop, which needs a network
  path into the private cluster that the module deliberately does not provide.
- There is no single record of which schema change reached which environment. Nothing stops two
  deployments from migrating the same database at the same time. Nothing detects a script that was edited
  after it ran, or a change made by hand outside the process.
- Production schema changes have no enforced review or approval step, which blocks change-management
  controls that SOC 2 and similar frameworks expect.

### Desired State

- Schema changes live in git, next to the application code, and are reviewed in pull requests like any
  other change. The pull request shows exactly which migrations will run and whether they apply cleanly.
- Merging promotes the same reviewed migrations through the environments in order (for example
  Development, then UAT, then Production). Production applies wait for an approval from someone other than
  the author.
- Every database records its applied migrations, with checksum, commit and pipeline run. A modified or
  missing migration stops the run before anything changes.
- Migrations run with a dedicated, least-privilege database role, from inside the private network, started
  on demand and authenticated without any static credential.
- Platform teams add the capability with one submodule block. Application teams add it with one call to the
  shared workflow.

### Business Impact

- **Benefits**: auditable, repeatable schema changes across environments; no manual database access for
  routine changes; no application runtime holding schema-change privileges; production changes gated by
  review and approval; faster recovery because each database's schema version is known.
- **Risks if not implemented**: schema drift between environments, failed deployments from migrations
  racing each other, broad standing privileges in application credentials, and audit findings for
  unreviewed production changes.

## Clarifications

### Session 2026-12-29

- Q: Which migration model must be supported? → A: Ordered, versioned change scripts only. Declarative
  desired-state diffing is out of scope (FR-005).
- Q: Where must the runner execute? → A: An on-demand runner inside the private network, provisioned by the
  submodule and connecting directly to the database (FR-011).
- Q: What is the shared workflow's scope for this release? → A: Shipped in this module's repository and
  versioned with the module's releases, so one tag pins both (FR-022).

## Infrastructure Requirements *(mandatory)*

### Functional Requirements

#### Submodule scope and composition

- **FR-001**: The capability MUST be delivered as an opt-in submodule of the cluster module. Consumers who do
  not use it MUST see no change in the root module's plan, resources or cost.
- **FR-002**: The submodule MUST take everything it needs about the cluster from the root module's outputs
  (cluster identifier, endpoint, port, database name, network placement, security group, encryption key,
  notification topic). It MUST NOT look the cluster up by naming convention (Principle VII).
- **FR-003**: One submodule instance MUST serve exactly one database of one cluster. A consumer who has
  several databases, or several independent migration repositories, MUST be able to use several instances
  against the same cluster without name or resource conflicts.
- **FR-004**: The submodule MUST follow the root module's `enabled`, `name_prefix`, `tags`, `data_tags` and
  `environment_type` conventions, and derive its defaults from `environment_type`.

#### Migration model and history

- **FR-005**: Migrations MUST be ordered, versioned change scripts: SQL files in a single directory of a git
  repository, each named with a unique, sortable version and a description, applied in version order. A
  version lower than the highest applied one MUST be rejected unless the instance explicitly allows
  out-of-order migrations. Repeatable scripts (re-run whenever their content changes, for views and
  functions) MUST be supported and run after the versioned ones.
- **FR-006**: Each target database MUST hold a migration history that records, for every applied migration:
  its version, description, content checksum, the commit it came from, the pipeline run that applied it,
  start and end times, and its outcome.
- **FR-007**: A run MUST stop, before making any change, when a migration recorded as applied has a
  different checksum from the file in the bundle, or is missing from it. An operator MUST be able to accept
  a deliberate change through a documented repair action that is itself recorded in the history.
- **FR-008**: Each migration MUST run in its own transaction by default, so that a failure leaves the
  database at the last successfully applied version. A migration MUST be able to opt out of the transaction
  for statements that cannot run inside one (for example concurrent index builds). Such migrations MUST be
  flagged in the pull request report.
- **FR-009**: The process MUST be forward-only by default. Undoing a change is a new forward migration.
  Recovery from a bad migration that cannot be undone that way uses the cluster's point-in-time restore, and
  the README MUST document the steps.
- **FR-010**: A new or restored database MUST be brought to the current version by applying the history it
  is missing, starting from whatever its own history table records (an empty database starts from the
  first migration).

#### Execution

- **FR-011**: Migrations MUST run from an on-demand runner that the submodule provisions inside the cluster's
  private network. The runner connects directly to the database over TLS, in the cluster's private subnets,
  with its own security group that the cluster's security group admits on the database port. The CI job
  never connects to the database; it only starts runs and reads their results through the provider's APIs.
- **FR-012**: Any compute the runner uses MUST start on demand for a run and stop when the run ends. Nothing
  MUST run, or be billed for compute, between runs.
- **FR-013**: Only one migration run MUST be able to change a given database at a time. A second run MUST
  wait up to a configurable limit (default 10 minutes) and then fail with a clear message. It MUST never run
  concurrently.
- **FR-014**: Each run MUST set a lock wait limit and a statement duration limit, so that a migration cannot
  block application traffic indefinitely. Defaults: lock wait 5 seconds in Enhanced types and 30 seconds in
  Baseline types; statement duration 15 minutes. A migration MAY override them explicitly.
- **FR-015**: The runner MUST support three modes:
  - **plan**: list the pending migrations and the non-transactional and destructive ones, without changing
    the database.
  - **validate**: apply the pending migrations inside a transaction against the target database and roll it
    back, reporting success or the first error. Non-transactional migrations are reported as not validated.
  - **apply**: apply the pending migrations and record them in the history.

  Validate MAY be disabled per instance. It is disabled by default in Production and MissionCritical, so a
  validation run never holds locks on production tables. Pull requests validate against the first
  environment instead.
- **FR-016**: Statements that remove data or objects (drop, truncate, column removal) MUST be listed in the
  plan report. In Enhanced environment types, apply MUST refuse a migration containing them unless the
  migration carries an explicit, reviewable allow marker.
- **FR-017**: A run MUST report, in a machine-readable result and a human-readable summary: the database
  version before and after, every migration applied with its duration, and any error with the failing
  statement's position. The result MUST NOT contain credentials or row data.

#### Identity and access

- **FR-018**: Each submodule instance MUST run as a dedicated migration database role. The consumer declares
  the role as an IAM-authenticated, read-write app user of the cluster module (for example
  `schema_migrator`), so the cluster module's setup creates it and role management stays in one place. The
  submodule receives the role's name and connect identifier, and grants only its runner permission to log
  in as it. The role:
  logs in only with short-lived identity-based authentication; owns the objects it creates in the schemas
  the consumer lists; has no superuser, role-creation or replication privilege; and cannot change roles,
  grants or extensions that the root module's setup manages.
- **FR-019**: Objects the migration role creates MUST be usable by the root module's existing application
  and human users according to their declared read-write or read-only access, without a grant in every
  migration (default privileges).
- **FR-020**: The CI pipeline MUST authenticate with a short-lived, federated identity. The submodule MUST
  create a pipeline identity whose trust is limited to the repositories and branches or deployment
  environments the consumer names, and whose permissions are limited to uploading bundles for, starting,
  and reading the results of runs for this one instance.
- **FR-021**: Migration content MUST NOT pass through Terraform inputs, state or plan output. The pipeline
  delivers it at run time as an immutable bundle. The runner MUST verify that the bundle's digest matches the
  one the pipeline recorded for the commit before applying anything.

#### Shared CI workflow

- **FR-022**: A reusable CI workflow MUST let an application repository run plan, validate and apply against
  a named environment by calling it with a small set of inputs (target instance, migrations directory,
  mode). The workflow MUST ship in this module's repository and be versioned by the module's releases, so a
  caller pins the workflow and the submodule to the same release tag. Release notes MUST flag workflow
  changes, and a workflow input or output change follows the same semantic-versioning rules as the module
  (Principle VI).
- **FR-023**: On a pull request, the workflow MUST publish the plan and validate results as a pull request
  comment or job summary, and fail the check when validation fails.
- **FR-024**: On merge, the workflow MUST promote the same bundle through the environments in the order the
  consumer configures. A later environment MUST NOT apply a bundle that failed or was not applied in an
  earlier one. Production and MissionCritical applies MUST wait for an approval through the CI platform's
  protected-environment mechanism.
- **FR-025**: The workflow MUST be pinned by version, MUST NOT need any long-lived secret in the calling
  repository, and MUST work with only the outputs the submodule exposes.

#### Operations

- **FR-026**: Run logs MUST go to centralized logging, encrypted with the module's key, with retention that
  follows the environment type and the instance's extended-retention setting (Baseline 7 days, Enhanced
  90 days, 365 days when extended retention is on). Consumers turn extended retention on when the cluster's
  `compliance_config` asks for extended log retention. The submodule cannot read that setting itself.
- **FR-027**: A failed or timed-out apply MUST notify the cluster's notification topic when alarms are on.
  This includes a run that ends without reporting, for example because it was killed. Such a run MUST be
  detected and reported as abandoned no later than the next run against the same database, or the next
  scheduled check.
- **FR-028**: After each successful apply, the runner MUST record a schema snapshot (object definitions, no
  data) as a run artifact. A scheduled drift check SHOULD be available that compares the live schema to the
  last snapshot and reports out-of-band changes.
- **FR-029**: Removing the submodule MUST leave the database schema, the migration history and the objects
  created by migrations in place. Only the runner, identities, storage and logs are destroyed.

#### Companion modules, examples and documentation

- **FR-030**: `modules/deployer` MUST grant the permissions to plan, apply and destroy the submodule, and
  `modules/cost-estimation` MUST include its billable resources, in the same change (Principle X).
- **FR-031**: `examples/complete` MUST use the submodule, and a sample migrations directory and caller
  workflow MUST be provided. The README MUST document setup, the migration file conventions, the repair
  action, the destructive-change marker, the rollback procedure and the expand/contract pattern for
  zero-downtime changes.
- **FR-032**: Plan-only tests MUST cover the submodule's defaults, each environment tier, the pipeline
  identity's trust scope and input validation.

### Non-Functional Requirements

#### Performance

- A run MUST execute its first migration statement within 3 minutes of the pipeline starting it.
- Plan and validate for a repository with up to 500 migrations, of which up to 20 are pending, MUST finish
  within 10 minutes, excluding the migrations' own execution time.
- The runner's own work (reading history, checking checksums, taking the lock) MUST add no more than
  30 seconds to a run.

#### Availability

- The runner, its storage or the CI platform failing MUST NOT affect the database's availability. The worst
  case is a delayed migration.
- An interrupted run MUST leave the database at the last fully applied migration, release its lock within
  the lock limit, and be safe to retry with no manual clean-up (except for a non-transactional migration
  that failed part-way, which the report MUST call out).
- During apply, application connections MUST NOT wait on a migration lock for longer than the lock wait
  limit (FR-014).

#### Security

- No static credential is created, stored or passed anywhere in the process: not in the calling
  repository, the workflow, Terraform state or the runner.
- All database connections use TLS. All stored bundles, logs and artifacts are encrypted at rest with the
  module's customer-managed key.
- The runner has no public address and accepts no inbound connections. Its outbound traffic is limited to
  the target database and HTTPS. The consumer MUST be able to narrow HTTPS to the platform API endpoints
  (for example private endpoint address ranges or managed prefix lists). The default allows HTTPS to any
  destination, and the README documents it.
- The pipeline identity can be assumed only from the named repositories and branches or environments, and
  can act only on its own instance.
- The migration role's privileges are limited to the listed schemas of its own database (FR-018).
- Bundle storage blocks public access, keeps object versions, and expires old bundles after a retention
  period (default 90 days in Baseline, 400 days in Enhanced).

#### Scalability

- At least 10 submodule instances MUST be able to target the same cluster.
- The history and checksum checks MUST handle at least 5,000 applied migrations per database.
- Runs against different instances (different databases) MUST be able to proceed in parallel.

## Service Level Objectives (SLOs) *(mandatory)*

- **Pipeline reliability**: at least 99% of runs whose migrations are valid complete without an
  infrastructure error, measured over a rolling 30 days from the run results.
- **Lead time**: a merged migration is applied to the first environment within 15 minutes of merge, at the
  95th percentile, measured from merge time to the history record's end time.
- **Mutual exclusion**: zero overlapping runs against one database, verified from the history and run logs.
- **Traceability**: 100% of applied migrations in every database link to a commit and a pipeline run.
- **Safety**: zero applies to Production or MissionCritical without a recorded approval, verified from the
  CI platform's deployment history.

## Cost Constraints *(mandatory)*

### Budget

- **Idle cost**: under USD 2 a month per submodule instance (bundle storage, logs and any image storage),
  with no compute billed between runs. The in-network runner adds no standing network cost because it reuses
  the consumer's existing egress path.
- **Per-run cost**: under USD 0.05 for a run that lasts 10 minutes or less.
- The submodule's estimate MUST appear in the cost-estimation output before apply (Principle III).

### Cost Optimization

- On-demand runner compute only; no standing instances, network appliances or new private endpoints are
  created by the submodule. It reuses the cluster's existing network placement.
- Short log and bundle retention in Baseline types; longer retention only in Enhanced types or with
  extended retention turned on.
- Validate runs reuse the target database instead of creating temporary databases or clusters.

## Compliance Requirements *(include if applicable)*

### Regulatory Frameworks

No framework is required by default (Principle V). The capability supports change-management controls
expected by SOC 2 (CC8.1), PCI-DSS (6.5) and similar frameworks:

- every production schema change is reviewed in a pull request and approved by someone other than its
  author before it applies;
- every change is traceable from the database history to the commit, the reviewer and the pipeline run.

### Data Requirements

- Run results, logs and snapshots contain schema definitions only, never row data or credentials.
- When `compliance_config` turns on extended retention, run logs, bundles and snapshots follow it.
- Bundles, logs and snapshots stay in the cluster's region.

## Success Criteria *(mandatory)*

### Code Validation

- [ ] The submodule and its example pass format, validate, lint and documentation checks.
- [ ] A root module plan without the submodule is identical before and after this change.
- [ ] Plan-only tests pass for defaults, Baseline and Enhanced tiers, pipeline trust scope and invalid inputs.
- [ ] All submodule resources carry the module's required tags.

### Security Validation

- [ ] Security scanning reports no unsuppressed HIGH or CRITICAL findings; every suppression has a reason.
- [ ] Plan output and state contain no credential and no migration content.
- [ ] The pipeline identity cannot be assumed from a repository or branch outside its trust list (tested).
- [ ] The migration role cannot create roles, change grants managed by the root module, or touch schemas
      outside its list (tested in a live run).
- [ ] The deployer policy is least privilege for the submodule's resources.

### Performance Validation

- [ ] A live run starts its first statement within 3 minutes.
- [ ] Plan and validate for 500 migrations with 20 pending finish within 10 minutes.
- [ ] A migration waiting on a lock held by an application transaction gives up within the lock wait limit.

### Operational Validation

- [ ] A pull request in a sample repository receives a plan and validate report; a failing migration fails
      the check.
- [ ] A merge applies migrations to Development, then UAT, and waits for approval before Production.
- [ ] Two simultaneous applies against one database: one runs, the other waits and then fails cleanly.
- [ ] Editing an applied migration stops the next run before any change; the repair action clears it and is
      recorded.
- [ ] A failed apply notifies the notification topic and leaves the database at the last good version.
- [ ] Removing the submodule leaves the schema and history intact.
- [ ] The cost estimate shows the submodule's idle cost within the budget.

## Assumptions *(include if making assumptions)*

- The consumer's CI platform is GitHub Actions, as the request names a GitHub shared workflow. The submodule's
  pipeline identity and run interface stay usable from any CI platform that can obtain a federated identity.
- The consumer's account already trusts the CI platform's federated identity provider (as set up by
  `terraform-aws-cicdrole`). The submodule creates a role that trusts it, not the provider itself.
- The migration runner uses an established open-source migration tool and a pinned, publicly available
  runner image. The choice of tool belongs to `/iac.plan`.
- The runner runs in the same private subnets as the cluster. Those subnets can reach the platform APIs
  the runner needs, through endpoints or NAT that the consumer already provides (the root module creates
  neither).
- The cluster module's initial SQL setup keeps creating roles, extensions and baseline grants. The migration
  role is an ordinary app user that the consumer declares there (FR-018), so the cluster module does not
  change.
- Environments are separate cluster deployments, each with its own submodule instance. The workflow promotes
  across them; it does not create them.
- Engineers write migrations by hand or generate them with their own tools. The process applies whatever
  files are committed.

## Out of Scope *(include if explicitly excluding items)*

- Application deployment, and ordering migrations relative to application rollout. The README documents
  the expand/contract pattern instead.
- Automatic undo scripts or automatic rollback of applied migrations.
- Online schema-change tooling for very large tables, and batched backfills that run longer than the
  statement duration limit.
- Declarative, desired-state schema management (diffing schema files against the live database).
- Generating migrations from application models or ORM definitions.
- Managing roles, users, grants and extensions through migrations (the root module's setup owns these).
- Cross-database or cross-cluster migrations in a single run, and database engines other than
  PostgreSQL-compatible.
- Creating CI platform resources (repositories, environments, protection rules); the README documents the
  settings consumers configure.

## Dependencies *(include if external dependencies exist)*

- `001-aurora-postgresql-cluster`: the cluster, its outputs, its initial SQL setup, its encryption key and its
  notification topic.
- A federated identity provider for the CI platform in the target account.
- Network egress from the cluster's private subnets to the required platform APIs.
- The CI platform's protected-environment and approval features, for production gating.
- A pinned runner image from a public registry, or a consumer-provided mirror of it.

## Notes

- `setup_config.additional_sql_statements` stays supported. The README should steer schema changes to
  migrations and keep the setup statements for bootstrap work.
- The migration role is not a reserved name. It is an ordinary app user, so existing configurations are
  unaffected. The README recommends `schema_migrator`.
