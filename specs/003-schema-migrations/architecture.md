# Architecture: GitOps Database Schema Migrations

**Feature**: `003-schema-migrations` | **Date**: 2026-12-29 | **Plan**: [plan.md](./plan.md) |
**Research**: [research.md](./research.md)

## 1. Component Topology

```text
                         GitHub (app repository)
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ caller workflow ── uses ──► kbrockhoff/terraform-aws-pgaurora/                │
 │   (PR, push main)            .github/workflows/schema-migrations.yml@vX.Y.Z   │
 │                              job: environment: ${{ inputs.environment }}      │
 └───────────────┬──────────────────────────────────────────────────────────────┘
                 │ OIDC token (sub = repo:org/app:environment:prod,
                 │             job_workflow_ref = …/schema-migrations.yml@refs/tags/vX.Y.Z)
                 ▼
 AWS account (one per environment, or shared)                  ┌──────────────────────────┐
 ┌──────────────────────────────────────────────────────────┐  │ ECR Public (us-east-1)   │
 │ IAM pipeline role ──► SSM parameter (run config JSON)     │  │ pgaurora-migrator:vX.Y.Z │
 │        │       └────► S3 artifact bucket (SSE-KMS)        │  └────────────┬─────────────┘
 │        │              bundles/ runs/ snapshots/           │               │ pull-through
 │        └──► ecs:RunTask ──► ECS cluster (Fargate)         │  ┌────────────▼─────────────┐
 │                               │                          │  │ ECR private cache repo    │
 │  VPC (private subnets, ≥2 AZ) ▼                          │  │ <prefix>/<alias>/…        │
 │  ┌────────────────────────────────────────────┐          │  └──────────────────────────┘
 │  │ Fargate task "migrate" (ARM64, no ingress)  │──logs──► CloudWatch Logs
 │  │  task role: rds-db:connect, S3 prefixes     │          │  /aws/rds/cluster/<id>/schema-migrations/<inst>
 │  │  SG ──5432──► cluster SG                    │          │        │ metric filter
 │  │  SG ──443───► S3, ECR, Logs, STS (VPCE/NAT) │          │        ▼
 │  └───────────────┬────────────────────────────┘          │  CloudWatch alarm ──► root SNS topic
 │                  │ TLS verify-full, IAM token             │
 │                  ▼                                        │  EventBridge Scheduler (optional drift)
 │  Aurora PostgreSQL writer (root module)                   │        └──► ecs:RunTask MODE=drift
 │   db: <database_name>                                     │
 │   role: schema_migrator (IAM, read_write, owns objects)   │
 │   schema_migrations.flyway_schema_history                 │
 │   schema_migrations.migration_runs                        │
 └──────────────────────────────────────────────────────────┘
```

**Ownership**:
- The root module owns the cluster, the `schema_migrator` role, its schemas and grants, the CMK and the
  SNS topic.
- The submodule owns every box between the OIDC role and the task.
- The runner owns everything inside the database below the schema level.

## 2. Run Sequence

### 2.1 Pull request (Development instance)

```text
caller PR job ─► reusable workflow (environment: development)
 1  configure-aws-credentials (OIDC → pipeline role of the Development instance)
 2  ssm get-parameter <config-parameter>           → cluster, task family, subnets, SG, bucket, log group
 3  tar --sort=name --mtime=@0 --owner=0 --group=0 -czf bundle.tgz <migrations-path>   (deterministic)
    sha256sum bundle.tgz → D
 4  s3api put-object bundles/<sha>/<D>.tar.gz --checksum-sha256 <b64(D)>
 5  ecs run-task --overrides MODE=plan,BUNDLE_KEY,BUNDLE_SHA256=D,GIT_COMMIT,RUN_ID,RUN_URL,ACTOR
 6  poll describe-tasks until STOPPED (≤ run_timeout + 5 min; else stop-task)
 7  s3 cp runs/<RUN_ID>/result.json, summary.md → job summary + PR comment (updated in place)
 8  repeat 5–7 with MODE=validate (when validate_allowed)
 9  exit non-zero when status ≠ ok
```

### 2.2 Merge to main (promotion)

```text
bundle job (no AWS): build bundle.tgz + D once → actions artifact
development job ─► reusable workflow (environment: development, bundle-artifact) → plan, apply
uat job         ─► needs development → reusable workflow (environment: uat)          → plan, apply
production job  ─► needs uat → reusable workflow (environment: production)
                    ⏸ GitHub environment protection (required reviewers ≠ author) → plan, apply
```

Each job re-uploads the **same artifact**, so the same digest `D` goes to its own environment's bucket, and
the runner refuses any other digest. The job graph means a later environment never runs after an earlier
environment failed (FR-024).

### 2.3 Inside the task (`migrate` entrypoint)

```text
start ─► trap EXIT: emit "MIGRATION_RESULT status=<s> run=<id>", upload result.json/summary.md
 │       trap TERM/INT: stop child tool, status=failed reason=terminated (stopTimeout 120 s)
 │       tools run as children of PID 1, so an OOM kill of the JVM is still reported
 │
 ├─ fetch:  head-object --checksum-mode ENABLED (sha256 == D?) → get-object → sha256sum == D? → untar
 │          (reject absolute paths, "..", links; reject files ≠ V*/R*.sql and *.sql.conf)
 ├─ scan:   transaction control or psql meta-commands → refuse (exit 2, all modes)
 │          destructive patterns → list; gate in apply when DESTRUCTIVE_GATE and no marker (exit 5)
 ├─ token:  generate-db-auth-token (fresh before each tool)
 ├─ lock:   psql coproc: loop pg_try_advisory_lock(k) every 5 s ≤ queue_timeout (else exit 3)
 ├─ runs:   CREATE TABLE IF NOT EXISTS migration_runs
 │          sweep: rows 'running' older than RUN_TIMEOUT+10min → 'abandoned', emit
 │                 "MIGRATION_RESULT status=abandoned run=<old id>" (alarm)
 │          INSERT row (status=running)
 ├─ mode:
 │   plan     flyway info -outputType=json → pending list + flags
 │   validate psql --single-transaction -v ON_ERROR_STOP=1 -f <pending transactional files…> ; ROLLBACK
 │   apply    flyway migrate (validateOnMigrate, afterConnect.sql timeouts, transactional.lock=false)
 │            → pg_dump --schema-only → snapshots/<id>/schema.sql + latest.sql
 │   repair   flyway repair → record changed checksums
 │   drift    pg_dump --schema-only ⟷ snapshots/latest.sql (diff -u) → exit 6 if different
 ├─ runs:   UPDATE row (status, version_after, ended_at, error)
 └─ unlock: pg_advisory_unlock; close coproc
```

## 3. Data Model (runner-owned)

`<history_schema>.flyway_schema_history` is Flyway's standard table and is not changed.

`<history_schema>.migration_runs`, created by the runner with `CREATE TABLE IF NOT EXISTS`:

| Column | Type | Notes |
|---|---|---|
| `run_id` | text, primary key | GitHub `run_id-run_attempt-job`, or `sched-<timestamp>` |
| `mode` | text | `plan`, `validate`, `apply`, `repair` or `drift` |
| `status` | text | `running`, `ok`, `failed`, `lock_timeout`, `bundle_rejected`, `destructive_blocked`, `drift` or `abandoned` |
| `git_commit` | text | 40-character SHA |
| `bundle_sha256` | text | |
| `actor` | text | GitHub actor |
| `run_url` | text | link to the workflow run |
| `version_before`, `version_after` | text | Flyway current version |
| `applied` | jsonb | `[{version, description, type, checksum, execution_ms}]` |
| `error` | jsonb | `{file, line, sqlstate, message}`, with no row data |
| `started_at`, `ended_at` | timestamptz | |

`result.json` (FR-017) mirrors one row, plus `pending`, `destructive` and `not_validated` lists, and
`schema_version`, a monotonic integer format version for the file.

## 4. Network Design

| From | To | Port | Path |
|---|---|---|---|
| Task ENI (private subnet) | Aurora writer | `port` (5432) | SG to SG; the cluster ingress rule is created by the submodule |
| Task ENI | S3 (bundles, results, snapshots, image layers) | 443 | S3 gateway endpoint, or NAT |
| Task ENI | ECR API and DKR | 443 | Interface endpoints, or NAT. The first pull of a new tag may need NAT. |
| Task ENI | CloudWatch Logs | 443 | Interface endpoint, or NAT |
| Task ENI | STS (task role credentials through the ECS agent) | n/a | Handled by Fargate; no task egress needed |
| GitHub runner | AWS public APIs (STS, SSM, S3, ECS, Logs) | 443 | Internet. It never reaches the VPC. |

- The runner SG has no ingress.
- `assignPublicIp = DISABLED`.
- The submodule creates no VPC endpoints, NAT or routes (Principle VII).

## 5. Failure Modes and Recovery

| Failure | Effect | Detection | Recovery |
|---|---|---|---|
| Migration SQL error (transactional file) | That file rolls back. The DB stays at the previous version. | exit 2, `status=failed`, alarm, workflow fails | Fix forward in a new file, or fix the failing file if it never applied, then re-run |
| Non-transactional file fails part-way | It may leave an INVALID index | Same as above. `result.json.error.non_transactional = true` | `DROP INDEX CONCURRENTLY`, then re-run (README runbook) |
| Applied file edited | Nothing runs | `validateOnMigrate` fails, exit 2 | Revert the edit, or run `repair` intentionally (recorded) |
| Concurrent run | The second run waits | `status=lock_timeout` after the queue limit, exit 3 | Re-run after the first one finishes. The workflow `concurrency` group normally prevents this. |
| App traffic holds a lock | The DDL waits up to `lock_timeout`, then fails | exit 2 with SQLSTATE `55P03` | Retry off-peak, or split the change |
| Bundle tampered or wrong | Nothing runs | `status=bundle_rejected`, exit 4 | Re-run from the workflow, which re-uploads |
| Destructive statement without marker (Enhanced) | Nothing runs | `status=destructive_blocked`, exit 5 | Add `-- pgaurora:allow-destructive <reason>` in a reviewed PR |
| Child tool killed (OOM of the JVM) | The current file's transaction aborts. | The shell reports `status=failed`, and the alarm fires. | Raise `runner.memory`, then re-run. |
| Task stopped (`StopTask`, Fargate task retirement) | SIGTERM, then SIGKILL after `stopTimeout` (120 s). The transaction aborts, and the lock is released when the connection drops. | The TERM trap reports `status=failed reason=terminated`. The alarm fires. | Re-run. Flyway resumes at the next pending version. |
| Task killed with no report (SIGKILL before the trap finishes) | Same as above. | The workflow sees the stop code. The next run or scheduled check marks the row `abandoned` and emits a result line, so the alarm fires then (FR-027). | Re-run. |
| Run exceeds `run_timeout` | `timeout` kills Flyway, and the transaction aborts | `status=failed` (timeout) | Raise `run_timeout`, or split the migration |
| Image pull fails (no egress for the first pull) | The task never starts | ECS stop reason `CannotPullContainerError` | Provide NAT for the first pull, or pre-pull the tag once |
| Bad migration applied (logic error) | Data is wrong or lost | Application monitoring | Forward fix, or point-in-time restore to a new cluster (README runbook) |
| Drift found | None, it is a report | exit 6, alarm (if on) | Investigate. Codify the change as a migration, or revert it by hand. |

## 6. Lifecycle

- **Create**:
  1. The consumer adds `schema_migrator` to the root `users_config.app_users`, with its schemas
     including `history_schema`.
  2. Apply the root module. Setup creates the role, schemas and grants.
  3. Add the submodule and apply it.
  4. Run the first migration from CI. An existing database needs a one-time `baseline_version` (Flyway
     `baselineOnMigrate`) and, where other roles own objects, ownership reassignment.
- **Upgrade the runner**: a module release bumps the pinned image digest. The task definition gets a new
  revision. Runs pick it up on their next `RunTask` because the pipeline uses the family name. The
  pull-through cache fetches the new tag on first pull.
- **Rotate credentials**: none exist. OIDC and task-role credentials are short-lived, and IAM DB tokens
  last 15 minutes.
- **Remove**: `terraform destroy` on the submodule removes roles, task, cluster, SG, ingress rule,
  parameter, alarm and log group. The bucket follows `force_destroy`. Database objects and both history
  tables stay (FR-029).
- **Restore from snapshot**: the restored cluster carries its own history tables, so the next run applies
  only the missing versions (FR-010).

## 7. Environment Matrix

| Setting | Ephemeral | Development | Testing | UAT | Production | MissionCritical |
|---|---|---|---|---|---|---|
| Tier | Baseline | Baseline | Baseline | Enhanced | Enhanced | Enhanced |
| `lock_timeout` | 30s | 30s | 30s | 5s | 5s | 5s |
| `statement_timeout` | 15min | 15min | 15min | 15min | 15min | 15min |
| `queue_timeout` | 10min | 10min | 10min | 10min | 10min | 10min |
| `run_timeout` | 60min | 60min | 60min | 60min | 60min | 60min |
| `allow_validate` | true | true | true | true | false | false |
| `destructive_gate` | false | false | false | true | true | true |
| Log retention (days) | 7 | 7 | 7 | 90 | 90 | 90 |
| …with `retention.extended` | 7 | 7 | 7 | 365 | 365 | 365 |
| Bundle and run retention (days) | 90 | 90 | 90 | 400 | 400 | 400 |
| Bucket `force_destroy` | true | true | true | false | false | false |
| Failure alarm | `alarms.enabled` (default off) | off | off | off | **on** | **on** |
| Task size | 0.5 vCPU / 1 GB | ← | ← | ← | ← | ← |
| Trust subjects (typical) | `pull_request`, `ref:refs/heads/*` | `pull_request`, `ref:refs/heads/main`, `environment:development` | `environment:testing` | `environment:uat` | `environment:production` | `environment:missioncritical` |

`None` uses the Development column, and every value can be overridden.
