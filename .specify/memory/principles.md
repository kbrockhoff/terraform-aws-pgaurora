<!--
Sync Impact Report
==================
Version change: 1.0.0 → 1.1.0
Bump rationale: MINOR. Principle IV's Enhanced-tier telemetry defaults were materially changed: UAT
is now excluded from "on by default" monitoring and alarms. No principle was removed or redefined.

Modified principles:
- IV. Instrument for Operability: monitoring, performance insight and alarms default to on for
  Production and MissionCritical only. In UAT they are available but opt-in.
- Implementation Approaches, Environment-Type Driven Defaults: the Telemetry row now matches.

Templates and guidance:
- ✅ specs/001-aurora-postgresql-cluster/spec.md, plan.md: references updated to v1.1.0
- ✅ .specify/templates/*.md and .claude/commands/iac.*.md: no change needed

Deferred TODOs: none

Previous report (1.0.0)
-----------------------
Version change: (unratified template) → 1.0.0
Bump rationale: first ratification. Every placeholder replaced with project-specific principles.

Modified principles: none (initial adoption)

Added sections:
- Cloud Architecture Principles
  I.   Design Secure by Default
  II.  Match Resilience to Environment Criticality
  III. Optimize Cost for Each Environment
  IV.  Instrument for Operability
  V.   Enable Compliance Without Imposing It
- IaC Code Principles
  VI.   Keep the Module Contract Small and Stable
  VII.  Compose Through Explicit Dependencies
  VIII. Keep Credentials Out of Code and State
  IX.   Validate Before Every Commit
  X.    Keep Companion Submodules in Lockstep
- Implementation Approaches
  - Environment-Type Driven Defaults
  - Incremental Capability Delivery
- Governance

Removed sections: none

Templates and guidance:
- ✅ .specify/templates/plan-template.md: Principles Check gates read this file dynamically; no change needed
- ✅ .specify/templates/spec-template.md: already has SLO, cost, security and compliance sections; no change needed
- ✅ .specify/templates/tasks-template.md: Polish phase now has deployer, cost-estimation and
  terraform-docs tasks (Principles IX, X)
- ✅ .claude/commands/iac.converge.md: outdated `.specify/memory/constitution.md` path changed to
  `.specify/memory/principles.md`
- ✅ .claude/commands/iac.principles.md: handoff prompt said "updated constitution"; now
  "updated principles"
- ✅ .claude/commands/iac.{analyze,checklist,clarify,enrichplan,implement,plan,specify,tasks}.md:
  already point to principles.md; no change needed
- ⚠ README.md: the Features list still holds template placeholders ("Feature 1..3"), and it claims
  "Multi-Cloud Support (AWS, Azure, GCP)" for an AWS-only module. Fix this during the MVP spec work.
- ⚠ AGENTS.md: the "Components" section still holds template placeholders

Deferred TODOs: none
-->
# Aurora PostgreSQL Terraform Module Principles

These principles govern `kbrockhoff/pgaurora/aws`: a reusable Terraform module, published to the
public registry, that provisions a production-grade Aurora PostgreSQL cluster and the resources it
owns. One codebase serves every environment type, from `Ephemeral` to `MissionCritical`. The
principles therefore say how each outcome scales. **Baseline** covers the Ephemeral, Development
and Testing types. **Enhanced** covers the UAT, Production and MissionCritical types.

## Cloud Architecture Principles

### I. Design Secure by Default

A database cluster holds the most sensitive data in any stack that uses this module, and many
consumers will accept the defaults unchanged. The secure configuration MUST be the default
configuration. Consumers MUST have to opt out of a control explicitly; they never have to opt in.

- **Baseline**: data is encrypted at rest with a customer-managed key and in transit, with TLS
  required. The cluster sits only in private subnets and is never publicly reachable. Network
  access is limited to the callers the consumer names. No static credentials are written by hand.
- **Enhanced**: everything in Baseline, plus deletion protection, a final snapshot on destroy,
  longer key deletion windows, and identity-based database authentication where the workload
  supports it.

### II. Match Resilience to Environment Criticality

The README's RPO/RTO table is a promise to consumers. Each environment type MUST be configured so
that it can meet the RPO and RTO it advertises, and it MUST NOT pay for resilience beyond that.
In MVP scope, resilience is a single-region property. Cross-region recovery is deferred (see
Incremental Capability Delivery).

- **Baseline**: a single writer is acceptable. Automated backups keep a retention period that
  meets the 24h RPO. The Ephemeral type may skip retention entirely.
- **Enhanced**: readers spread across Availability Zones, so a failure promotes a reader rather
  than restoring from backup. Point-in-time recovery has enough retention to meet the
  1h RPO (Production) or 5m RPO (MissionCritical). Recovery steps are documented well enough that
  an operator can complete them within the RTO.

### III. Optimize Cost for Each Environment

An idle Aurora cluster can become the largest line item in a non-production account. Cost MUST
scale with how much each environment type is used and how critical it is. The expected monthly
cost MUST be visible before apply.

- **Baseline**: capacity-on-demand compute that can scale toward zero when idle. The smallest
  viable footprint, with no standby readers. Short retention periods.
- **Enhanced**: capacity sized for steady production load (provisioned instances, or on-demand
  capacity with a higher floor). Readers are sized to take over the writer's load. The extra
  cost of each Enhanced control is visible in the module's cost estimate.

### IV. Instrument for Operability

Database incidents are diagnosed from logs and metrics that were captured before the incident.
They cannot be recreated afterwards. The module MUST give operators the telemetry they need to
detect problems, diagnose them and set capacity, at a depth that matches the environment type.

- **Baseline**: engine logs are exported to centralized logging with short retention. Default
  service metrics are available. Monitoring and alarms are off by default but can be switched on.
- **Enhanced**: for Production and MissionCritical, monitoring, query-level performance insight
  and alarms are on by default. UAT is production-like for cost reasons and is the exception:
  there, these controls are available but opt-in, as in Baseline. Whenever alarms are on, they
  cover availability, CPU or capacity pressure, storage, connections and replica lag, and they
  route to a notification topic that the consumer supplies or the module creates.

### V. Enable Compliance Without Imposing It

The module does not target any single regulatory regime. Its consumers may still operate under
SOC 2, HIPAA, PCI-DSS or similar requirements. Compliance controls MUST be available as
first-class, documented options. They MUST NOT be defaults that burden consumers who do not need
them.

- **Baseline**: the controls exist but are off. Encryption and private placement (Principle I)
  already satisfy the common baseline expectations.
- **Enhanced**: consumers can turn on database audit logging (session, DDL and role changes),
  extended log retention and backup retention, each with a single documented input, and without
  restructuring their configuration.

## IaC Code Principles

### VI. Keep the Module Contract Small and Stable

This module is published to the public registry and used by stacks outside Brockhoff Cloud, so
its interface is a public API. Every input, output and default is a commitment.

- Inputs MUST be minimal and grouped into typed objects (`encryption_config`, `alarms_config`,
  and so on). Each input has a description and a `validation` block wherever a bad value could
  produce an invalid or insecure cluster.
- `environment_type` MUST drive defaults. `None` remains the escape hatch for fully custom
  configuration. New knobs SHOULD extend the environment defaults map rather than add top-level
  variables.
- Outputs MUST expose only what composition needs: endpoints, ports, ARNs, the security group ID
  and the secret ARN. Internal resource objects are never exposed.
- Releases follow semantic versioning through release-please. Removing or renaming an input or
  output, or changing a default in a way that changes existing clusters, is a MAJOR change.

### VII. Compose Through Explicit Dependencies

A focused module is easier to reason about, test and secure than an all-in-one module. This module
MUST create the cluster and the resources it owns: instances, parameter groups, security group,
encryption key, log groups, alarms and notification topic. It MUST NOT create shared foundations
such as VPCs, subnets or DNS zones.

- Network placement comes from `NetworkTags` subnet lookups, centralized in `dependencies.tf`.
  Consumers never pass subnet IDs that differ between environments.
- Names derive from `name_prefix`, and tags from `tags` / `data_tags`. Both are generated by
  `terraform-external-context`. Module metadata tags (`ModuleName`, `ModuleVersion`,
  `ModuleEnvType`) are applied to every resource.
- The module builds directly on `hashicorp/aws` resources. Third-party module dependencies SHOULD
  be avoided, so the interface stays under this project's control and the supply chain stays
  small.
- Policies use `aws_iam_policy_document`, not inline JSON. Dependencies are expressed as
  references, never as naming conventions.

### VIII. Keep Credentials Out of Code and State

Terraform state, plan output and CI logs are copied widely. A credential that enters any of them
must be treated as leaked.

- The master password MUST be generated and rotated by the service, using RDS-managed master
  credentials in AWS Secrets Manager encrypted with the module's key. It is never a module input
  or output.
- Variables and outputs that could carry sensitive values MUST be marked `sensitive`.
- Examples and tests MUST NOT contain real credentials, account IDs or endpoints.

### IX. Validate Before Every Commit

Consumers adopt new versions on trust. Every change MUST pass the same automated gates locally
that CI enforces.

- `make pre-commit` runs `terraform fmt`, `terraform validate` on every submodule and example,
  TFLint with the AWS ruleset, and `terraform-docs`. Checkov MUST pass in CI. Any skipped check
  is documented next to the skip with its reason.
- Terratest tests in `test/` verify the module contract through plan-only runs of
  `examples/defaults` and `examples/complete`. Each test checks one concern: defaults, a feature
  flag, an environment type, or input validation.
- New inputs and behaviors appear in `examples/complete` and the README in the same change.

### X. Keep Companion Submodules in Lockstep

Two submodules are part of the module's contract. `modules/deployer` gives CI/CD least-privilege
permissions to plan, apply and destroy the module. `modules/cost-estimation` provides the
pre-apply cost visibility that Principle III requires. Either becomes wrong the moment the parent
module changes without it.

- Any change that adds or changes a resource type, or the IAM actions it needs, MUST update
  `modules/deployer` in the same change. The role, OIDC trust and state backend stay in
  `terraform-aws-cicdrole`.
- Any change that adds or resizes a billable resource MUST update `modules/cost-estimation` in
  the same change, with pricing filters validated against the AWS Pricing API.

## Implementation Approaches

### Environment-Type Driven Defaults

`environment_type` is the single decision point for complexity. Specs and plans MUST say which
tier each capability belongs to. Exact values (ACU ranges, instance classes, retention days) are
fixed in the spec and plan, not here.

| Concern | Baseline (Ephemeral / Development / Testing) | Enhanced (UAT / Production / MissionCritical) |
|---------|----------------------------------------------|-----------------------------------------------|
| Compute | Serverless v2, scale toward zero | Provisioned, or Serverless v2 with a production floor |
| Topology | Single writer | Writer plus readers across AZs (UAT may use one reader) |
| Recovery | Backups to meet 24h RPO (Ephemeral: none) | PITR to meet 12h / 1h / 5m RPO |
| Protection | Destroy freely, short key deletion window | Deletion protection, final snapshot, 14–30 day key window |
| Telemetry | Logs exported; monitoring and alarms opt-in | Production and MissionCritical: monitoring, performance insight and alarms on. UAT: opt-in |
| Compliance | Controls available, off | Controls available, enabled per consumer need |

UAT is production-like with some cost savings, which matches the README. Any deviation from the
tier defaults MUST be possible through the typed config objects, or through `environment_type =
"None"`.

### Incremental Capability Delivery

The MVP delivers a complete, secure, single-region cluster that meets every environment type's
promise within one region. Later capabilities arrive as opt-in feature flags in MINOR releases,
so existing consumers never have to migrate. Examples are a cross-region Global Database,
cross-region backup copies, a connection proxy and blue/green upgrades. A capability is added
when a consumer requirement justifies it, not because it is available.

## Governance

**Authority and precedence**: these principles are the highest-ranking guidance for this module.
They override individual preferences and conflicting operational guidance. `/iac.analyze` and
`/iac.converge` treat a violation of a MUST statement as CRITICAL.

**Compliance review**: every spec, plan and task list MUST show alignment. Plans complete the
Principles Check gate. Pull requests are reviewed against Principles VI–X, and CI enforces the
automated parts of Principle IX.

**Justification for complexity**: enabling an Enhanced-tier capability in a Baseline environment
type requires a documented reason in the plan's Complexity Tracking table. So does adding a new
top-level input.

**Deviations**: an exception to a MUST statement requires a documented rationale in the plan and a
beads issue that tracks its removal or the amendment it suggests. Recurring exceptions are reviewed
as candidates for an amendment.

**Amendments**: amendments are made through `/iac.principles` and versioned semantically. MAJOR
means a principle is removed or redefined. MINOR means a principle or section is added or
materially expanded. PATCH means a clarification. Each amendment updates the Sync Impact Report
and propagates to the dependent templates and commands.

**Operational guidance**: these principles set out WHAT and WHY. `AGENTS.md` (imported by
`CLAUDE.md`, and linked from `.agents/agents.md`) holds the day-to-day HOW: style, file layout and
test patterns. It may change more often but MUST NOT contradict these principles.

**Version**: 1.1.0 | **Ratified**: 2026-12-26 | **Last Amended**: 2026-12-26
