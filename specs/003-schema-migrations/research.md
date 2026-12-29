# Research: GitOps Database Schema Migrations

**Feature**: `003-schema-migrations` | **Date**: 2026-12-29 | **Plan**: [plan.md](./plan.md)

All findings were checked against vendor documentation, GitHub release data, the Alpine package index and
the AWS Pricing API on 2026-12-29. "Unverified" marks anything that could not be confirmed.

## 1. Technology Decisions

### 1.1 Cloud provider, IaC tool and providers

- **Decision**: AWS, Terraform >= 1.11, and `hashicorp/aws >= 6.50`, the same as the root module and the
  CDC submodules. No other providers.
- **Rationale**: the submodule ships inside this module and must accept the same constraints. Everything it
  creates exists in the AWS provider: ECS, S3, IAM, ECR pull-through cache, SSM, CloudWatch and
  EventBridge Scheduler.
- **Alternatives**: `awscc` is not needed, because every resource here has an AWS provider resource.

### 1.2 Migration engine

- **Decision**: Flyway Community 13.15.0 (released 2026-12-16), with an Apache 2.0 engine.
- **Rationale**: it is the only candidate whose free edition covers every MUST in the spec natively:
  - versioned `V` and repeatable `R__` scripts (FR-005);
  - checksum validation on migrate (FR-007);
  - `repair` (FR-007);
  - a per-script `executeInTransaction` setting in `.sql.conf` files, plus auto-detection of statements
    that cannot run in a transaction (FR-008);
  - a database lock (FR-013);
  - `info` JSON for plan output (FR-015).

  Its paid-only features are dry run, code analysis rules and drift. They are not needed, because the
  entrypoint implements FR-015, FR-016 and FR-028 with `psql` and `pg_dump`.
- **Alternatives considered** (full comparison table in [plan.md](./plan.md#research)):

  | Candidate | Why rejected |
  |---|---|
  | Atlas Community 1.4.0 | No repeatable scripts. A fully applied file that is edited and re-hashed passes. Lint is a Pro feature in the default binary, and the community docs contradict each other. Its real advantages are a 14 MB image and native IAM tokens. |
  | Liquibase Community 5.0.5 | Since 5.0 its licence is FSL-1.1 (not OSI). A crashed run leaves a stale lock-table row. Policy checks are paid. It offers nothing extra for plain SQL files. |
  | pgschema 2.1.0 | Declarative only, with no history table or versioned scripts, which conflicts with clarification Q1. |
  | Bytebase 3.26.0 | Needs a standing server plus a metadata PostgreSQL, and approvals are paid. |
  | `aws-samples/rds-db-schema-migrations-cicd` | CDK v1, Knex in a Lambda, no IAM auth, no checksums. Kept only as a pattern. |
  | `ziedbentahar/db-schema-migration-with-custom-resources` | No licence. Ties migrations to the IaC apply, which conflicts with FR-021. |

### 1.3 Runner compute

- **Decision**: one ECS Fargate task per run, on ARM64 by default, with 0.5 vCPU and 1 GB.
- **Rationale**:
  - there is no idle cost (FR-012);
  - there is no 15-minute ceiling (FR-014 allows 15-minute statements, and a run can last 60 minutes);
  - it reuses the `cdc-debezium` patterns (task definition, SG, pull-through cache).
- **Alternatives**:
  - Lambda: its 15-minute ceiling breaks FR-014, and the image would still be a container.
  - CodeBuild in the VPC: costs per build minute, needs a VPC configuration per project, and adds a
    second CI system.
  - GitHub self-hosted runners in the VPC: standing compute, and a much larger attack surface.

### 1.4 Runner image

- **Decision**: a module-built image, `public.ecr.aws/<alias>/pgaurora-migrator`, released with the module
  and built for `linux/arm64` and `linux/amd64`. Contents:
  - Alpine 3.25 (current, 3.25.1);
  - `postgresql17-client` 17.12;
  - `openjdk21-jre-headless` 21.0.13. Flyway 13 needs Java 21;
  - Flyway 13.15.0, the **no-JRE** tarball from GitHub Releases
    (`flyway-commandline-13.15.0.tar.gz`, about 317 MB before pruning);
  - `aws-cli` 2.40, `jq`, `coreutils`;
  - the RDS global CA bundle;
  - the `migrate` entrypoint.
- **Rationale**:
  - Flyway's bundled-JRE tarballs cover only linux-x64 and linux-alpine-x64, with no Linux ARM64, so the
    no-JRE tarball plus the Alpine JRE is the only ARM64 path;
  - no upstream image can fetch and verify bundles, mint IAM tokens, hold the run lock and dump schemas.
- **Size control**: prune every JDBC driver except PostgreSQL from `drivers/`. Delete the Flyway `jre/`
  directory, if present. Fail the build above 300 MB compressed.
- **Telemetry**: set `REDGATE_DISABLE_TELEMETRY=true`. Community needs no `flyway auth`; expect an
  informational "not signed in" log line.
- **Alternatives**:
  - the official `flyway/flyway` image (about 400 MB, multi-arch) as a base: it is Debian or Ubuntu
    based, has no `psql` 17 or AWS CLI, and adding them makes it larger than Alpine;
  - Docker Hub or GHCR for publishing: an ECR pull-through cache from either needs a credential secret,
    while ECR Public needs none.

### 1.5 Image distribution

- **Decision**: publish to ECR Public in us-east-1 from GitHub Actions through OIDC
  (`ecr-public:*` push actions plus `sts:GetServiceBearerToken`). Consumers pull through an ECR
  pull-through cache rule for `public.ecr.aws`, which needs no credential.
- **Notes**:
  - A default registry alias is assigned automatically with the first repository. A custom alias
    (`kbrockhoff`) must be requested and approved, and cannot be changed afterwards.
  - The first pull of a new tag may need internet egress even when ECR VPC endpoints exist.
  - The execution role needs `ecr:BatchImportUpstreamImage` and `ecr:CreateRepository` on the cache
    prefix.
  - A repository creation template that uses KMS or tags needs a creation role, as in `cdc-debezium`.

### 1.6 Database authentication

- **Decision**: IAM database authentication. `aws rds generate-db-auth-token` runs inside the task with the
  task role.
- **Facts**:
  - The token is a SigV4 presigned URL (`X-Amz-Expires=900`) signed locally; it is not logged in CloudTrail.
  - It is checked only when connecting, so existing sessions survive its expiry.
  - The entrypoint mints a new token before each tool invocation, because one run calls psql (lock),
    Flyway and pg_dump.
  - AWS gives no per-second connection limit for Aurora PostgreSQL IAM auth, but says to budget
    300–1000 MiB of extra database memory. A run opens at most 3 connections.
- **TLS**: libpq uses `sslmode=verify-full sslrootcert=/etc/ssl/rds-global-bundle.pem`. pgjdbc uses
  `?sslmode=verify-full&sslrootcert=…`; with `sslmode` set, pgjdbc ignores `ssl=true`.

### 1.7 Locking, timeouts and transactions

- **Run lock**: `pg_try_advisory_lock`, retried every 5 seconds up to the queue limit, held by a `psql`
  session for the whole run. PostgreSQL's docs do not say that `lock_timeout` covers advisory locks, so
  the plan does not rely on it.
- **Flyway lock**: set `postgresql.transactional.lock=false` (`FLYWAY_POSTGRESQL_TRANSACTIONAL_LOCK`).
  Flyway's docs warn that the default transactional lock causes problems with `CREATE INDEX CONCURRENTLY`.
- **Session timeouts**: an `afterConnect.sql` callback sets `lock_timeout` and `statement_timeout`.
  `initSql` is deprecated and removed in Flyway 13. `statement_timeout` includes lock waits, so
  `lock_timeout` must be lower to take effect, and the defaults (5 seconds or 30 seconds, against
  15 minutes) satisfy that.
- **Validate mode**: `psql --single-transaction -v ON_ERROR_STOP=1`. PostgreSQL's docs say the option has no
  effect if the files contain `BEGIN`, `COMMIT` or `ROLLBACK`, so the entrypoint refuses such files in
  every mode. Non-transactional statements (`CREATE INDEX CONCURRENTLY`) cannot run in a transaction, so
  their files are skipped and reported as `not_validated`.
- **Failed concurrent index**: it leaves an `INVALID` index. The README documents
  `DROP INDEX CONCURRENTLY` and retry as the recovery.

### 1.8 Snapshots and drift

- **Decision**: `pg_dump --schema-only --lock-wait-timeout=<lock_timeout> -n <schema>…` after every apply,
  plus a `drift` mode that compares a new dump with `snapshots/latest.sql`.
- **Facts**:
  - pg_dump 17 reads servers back to 9.2, so 15 and 16 are covered.
  - It needs no superuser, but needs SELECT on every dumped table to take ACCESS SHARE locks. The migrator
    owns, or has ALL on, its schemas.
  - It does not dump objects outside the selected schemas.

### 1.9 CI identity and promotion

- **Decision**: the GitHub OIDC trust conditions are:
  - `aud = sts.amazonaws.com`;
  - `sub` `StringLike` the consumer's subjects;
  - `job_workflow_ref` `StringLike` this repository's released reusable workflow (`…@refs/tags/v*`).
- **Facts**:
  - `sub` is `repo:ORG/REPO:environment:NAME` whenever the job names an environment. It is
    `…:pull_request` for PR events with no environment, and `…:ref:refs/heads/BRANCH` otherwise.
  - In a reusable workflow, `sub` carries the **caller's** repo, plus the environment named by the called
    job.
  - `job_workflow_ref` carries the called workflow's path and ref.
  - AWS STS supports these GitHub condition keys: `job_workflow_ref`, `repository`, `repository_id`,
    `repository_owner_id`, `environment`, `ref`, `workflow`, `actor` and `actor_id`. AWS recommends the
    immutable `*_id` keys, so `pipeline_identity.repository_ids` is offered as an extra optional
    condition.
  - A reusable workflow job may set `environment: ${{ inputs.environment }}`. Callers cannot set
    `environment:` on the calling job. GitHub does not say outright that the caller's environment
    protection rules apply; the `sub` example implies it. That needs checking in a live run (quickstart
    step 4).
  - Fork PRs get a read-only `GITHUB_TOKEN` and therefore no OIDC token, unless an admin enables write
    tokens for fork PRs. `pull_request_target` is the risky exception, and the README forbids it in
    callers.
  - The caller's organization must allow public reusable workflows.
- **ECS IAM**:
  - RunTask supports these condition keys: `ecs:cluster`, `ecs:capacity-provider`,
    `ecs:enable-execute-command`, `ecs:enable-ebs-volumes`, `ecs:task-cpu` and `ecs:task-memory`.
  - DescribeTasks and StopTask support `ecs:cluster`.
  - The RunTask resource is `task-definition/FAMILY:*`.
  - **No key restricts container overrides**: not environment, command or role. Only `iam:PassRole`
    limits role overrides.
  - So the plan scopes access by environment instance, not by mode. The pipeline policy denies
    `ecs:enable-execute-command = true`.
- **S3**:
  - No condition key can require a SHA-256 checksum on PutObject. S3 adds CRC64NVME by default.
  - The workflow uploads with `put-object --checksum-sha256`. The runner reads it back with
    `head-object --checksum-mode ENABLED` and also hashes the file.

### 1.10 Log group naming

- **Decision**: `/aws/rds/cluster/<cluster_id>/schema-migrations/<instance>`.
- **Facts**:
  - Only names starting `aws/` (no leading slash) are reserved; `/aws/…` is allowed.
  - Aurora PostgreSQL exports to `/aws/rds/cluster/<id>/postgresql`, and Limitless shard groups export to
    `…/<shard-group>/postgresql`. Neither collides.
  - The name falls under the root key policy's `/aws/rds/cluster/<id>/*` CloudWatch Logs allowance, so the
    root module does not change (FR-001).
  - A side effect: IAM or console filters on that prefix also match this group. The README documents it.

### 1.11 Pricing (us-east-1)

| Item | Price | Usage per instance | Monthly |
|---|---|---|---|
| Fargate ARM64 vCPU | $0.03238 per vCPU-hour | 0.5 vCPU × 10 min × 30 runs | $0.08 |
| Fargate ARM64 memory | $0.00356 per GB-hour | 1 GB × 10 min × 30 runs | $0.02 |
| ECR private storage (cached image) | $0.10 per GB-month | about 0.3 GB | $0.03 |
| S3 Standard | $0.023 per GB-month | under 0.1 GB of bundles, runs and snapshots | under $0.01 |
| CloudWatch Logs | $0.50 per GB ingested, $0.03 per GB-month | about 20 MB | about $0.01 |
| CloudWatch alarm (when on) | $0.10 per alarm-month | 1 | $0.10 |
| SSM standard parameter | free | 1 | $0 |
| EventBridge Scheduler (drift, optional) | first 14M invocations free | 30 | $0 |

The idle cost (no runs) is about $0.03, or $0.13 with the alarm. With 30 ten-minute runs a month it is
about $0.13, or $0.23 with the alarm. All of these are within the spec's USD 2 idle and USD 0.05-per-run
budgets.

## 2. Well-Architected Framework Mapping (AWS, 6 pillars)

| Pillar | Components | Practices applied |
|---|---|---|
| Operational Excellence | Workflow, runner, history tables, logs | Every change goes through a PR (OPS05). Plan and validate before apply. A machine-readable `result.json` and a `summary.md` record each run. One run history per database (`migration_runs`). Runbooks in the README for repair, rollback, failed concurrent indexes and drift. Small, frequent, reversible changes, with expand/contract documented (OPS06). |
| Security | OIDC role, task role, SG, bucket, image | No long-lived credentials (SEC02): OIDC to STS, task role to IAM DB auth. Least privilege per role, with resource and condition scoping (SEC03). Trust pinned to the repo, the environment and the released workflow ref. Network: no ingress, egress only to the cluster SG and 443 (SEC05). Encryption at rest with the module CMK, and TLS verify-full in transit (SEC08, SEC09). Supply chain: pinned digests, Trivy, SBOM, cosign signature, minimal image (SEC06). |
| Reliability | Lock, transactions, retries | Mutual exclusion through the DB advisory lock and the workflow `concurrency` group. Per-script transactions, so failures leave a known version (REL11). Idempotent retries. Timeouts on locks, statements and the run. A failure does not affect database availability (REL10). Point-in-time restore is the recovery of last resort. |
| Performance Efficiency | Fargate sizing, image | Right-sized 0.5 vCPU / 1 GB, with overrides up to 4 vCPU / 8 GB. ARM64 (Graviton) by default. Image under 300 MB, cached in-region through pull-through. A 3-minute budget to the first statement (spec NFR). |
| Cost Optimization | All | No standing compute (COST06). Pay per run. Lifecycle expiry on bundles and runs. Log retention tiered by environment. No NAT or VPC endpoints created. The estimate appears in the cost-estimation output (COST02). |
| Sustainability | Compute, storage | Graviton by default. Compute only while a run is active. Short retention in Baseline tiers. A single small image shared across instances through the cache. |

## 3. Curated Modules

| Component | Curated option | Decision |
|---|---|---|
| ECS cluster, task definition | `terraform-aws-modules/ecs/aws` (`//modules/cluster`) | **Direct resources.** Principle VII says to avoid third-party modules. The submodule needs one cluster and one task definition with no service, which is about 40 lines of resources. |
| S3 bucket | `terraform-aws-modules/s3-bucket/aws` | **Direct resources**, the same as `cdc-*` (DLQ bucket). Keeps Checkov skips and the bucket policy explicit. |
| IAM OIDC role | `terraform-aws-modules/iam/aws` (`//modules/iam-role`, GitHub OIDC) | **Direct resources** with `aws_iam_policy_document` (Principle VII). The `job_workflow_ref` and `repository_id` conditions are explicit. |
| GitHub OIDC provider | `terraform-aws-cicdrole` (owned by the maintainer) | **Referenced, not created.** The consumer passes `oidc_provider_arn`. |

No module versions need pinning, because no external modules are used.

## 4. Best Practices and Pitfalls

1. **Object ownership.** Only the owner can ALTER a PostgreSQL object. Make `schema_migrator` the sole
   object creator in its schemas, and reassign existing objects once. Other read-write app users still get
   DML through default privileges.
2. **Never edit applied migrations.** Fix forward. `repair` exists for deliberate whitespace or comment
   changes, and its use is recorded.
3. **Expand/contract.** Add the nullable column, backfill in batches, switch the code, then drop in a later
   release behind the destructive marker.
4. **Concurrent indexes.** Put one statement per file with `executeInTransaction=false`. Expect an INVALID
   index on failure.
5. **Lock budgets.** Keep `lock_timeout` low in production, since a blocked `ALTER TABLE` queues every
   later query on that table.
6. **No transaction control in files.** It would break validate and Flyway's own transaction handling.
   The runner refuses it.
7. **Pin the reusable workflow by tag**, and keep `job_workflow_ref` trust on tags only. A branch ref would
   let an unreleased workflow assume production roles.
8. **Never use `pull_request_target`** in callers, since it gives fork PRs write permissions.
9. **No placeholders.** `placeholderReplacement=false`, so `${…}` in SQL (for example in PL/pgSQL) is not
   mangled, and validate and apply run identical SQL.
10. **pg_dump version.** The client major version must be at least the server's. Ship a new image before
    the root module accepts PostgreSQL 18.
11. **First image pull.** It may need internet egress even with ECR endpoints. Test with each new image
    tag.

## 5. References

- Flyway: editions https://www.red-gate.com/products/flyway/editions; system requirements
  https://documentation.red-gate.com/flyway/getting-started-with-flyway/system-requirements/command-line-and-api-requirements;
  configuration https://documentation.red-gate.com/fd/reference/configuration/flyway-namespace;
  transactions https://documentation.red-gate.com/fd/migration-transaction-handling-273973399.html;
  PostgreSQL https://documentation.red-gate.com/fd/postgresql-database-277579325.html;
  `info` https://documentation.red-gate.com/flyway/reference/commands/info;
  environment variables https://documentation.red-gate.com/fd/reference/environment-variables;
  releases https://github.com/flyway/flyway/releases
- Atlas: https://atlasgo.io/community-edition, https://atlasgo.io/versioned/apply
- Liquibase FSL: https://www.liquibase.com/blog/liquibase-community-for-the-future-fsl
- pgschema: https://www.pgschema.com, https://github.com/pgplex/pgschema
- Bytebase: https://docs.bytebase.com/introduction/supported-databases, https://www.bytebase.com/pricing/
- Samples: https://github.com/aws-samples/rds-db-schema-migrations-cicd,
  https://github.com/ziedbentahar/db-schema-migration-with-custom-resources
- S3 Tables / Iceberg:
  https://docs.aws.amazon.com/AmazonS3/latest/userguide/s3-tables-integrating-open-source.html,
  https://docs.aws.amazon.com/athena/latest/ug/gdc-register-s3-table-bucket-cat.html,
  https://github.com/hashicorp/terraform-provider-aws/blob/main/internal/service/s3tables/table.go
- PostgreSQL 17: https://www.postgresql.org/docs/17/app-psql.html,
  https://www.postgresql.org/docs/17/app-pgdump.html,
  https://www.postgresql.org/docs/17/runtime-config-client.html,
  https://www.postgresql.org/docs/17/sql-createindex.html
- Alpine: https://alpinelinux.org/releases/,
  https://pkgs.alpinelinux.org/package/v3.25/community/aarch64/postgresql17-client
- GitHub OIDC: https://docs.github.com/en/actions/reference/security/oidc,
  https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-with-reusable-workflows
- AWS IAM GitHub condition keys:
  https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_iam-condition-keys.html
- ECS service authorization:
  https://docs.aws.amazon.com/service-authorization/latest/reference/list_amazonelasticcontainerservice.html
- ECR pull-through cache: https://docs.aws.amazon.com/AmazonECR/latest/userguide/pull-through-cache.html;
  ECR Public: https://docs.aws.amazon.com/AmazonECR/latest/public/public-registries.html
- IAM DB auth: https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/UsingWithRDS.IAMDBAuth.html
- CloudWatch Logs naming:
  https://docs.aws.amazon.com/AmazonCloudWatchLogs/latest/APIReference/API_CreateLogGroup.html
- AWS Well-Architected Framework: https://docs.aws.amazon.com/wellarchitected/latest/framework/welcome.html
