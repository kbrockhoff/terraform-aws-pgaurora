# Infrastructure Specification: Change Data Capture (CDC) Support

**Spec ID**: `002-cdc-streaming`
**Created**: 2026-12-28
**Status**: Draft
**Input**: User description: "add CDC support to module with three options: External where just the
database is configured to support it. DMS where a submodule is included which sets up AWS database migration
service. Debezium where a submodule is included which sets up Debezium and managed Kafka. In both the DMS and
Debezium cases, user must supply an S3tables bucket where raw Iceberg files will be written to"

## Executive Summary *(mandatory)*

This specification adds change data capture (CDC) to the PostgreSQL-compatible cluster module defined in
`001-aurora-postgresql-cluster`. CDC streams every committed row change (insert, update, delete) out of the
database so other systems can use it without querying the database.

Consumers pick one of three CDC modes, or leave CDC off (the default):

| Mode | What the module provides | Who runs the pipeline |
|------|--------------------------|-----------------------|
| `external` | The database is made ready for CDC: logical change streaming on, a replication user, a publication, network access for listed sources, and lag alarms. | The consumer, with their own tool. |
| `dms` | Everything in `external`, plus a submodule that provisions a complete **managed database migration service** pipeline. The pipeline writes raw change records to a single raw change-log table in an **open table format (Iceberg)**, in a consumer-supplied **managed table bucket**. | The module. |
| `debezium` | Everything in `external`, plus a submodule that runs the **open-source Debezium CDC engine** as a standalone application on **serverless containers**, publishing to a **managed data stream**, with managed delivery of raw change records to a raw change-log table in a consumer-supplied managed table bucket. | The module. |

In both pipeline modes the consumer MUST supply the managed table bucket. Everything else the pipeline needs,
infrastructure and applications, is provisioned by the submodule. Each submodule MUST use the simplest
available path to the raw table: managed services only, no custom code to write or run, and as few
components as possible.

With on-demand compute, a CDC-enabled cluster still scales down when idle, but only to the lowest non-zero
capacity. It does not pause at zero (FR-006). The platform does not pause a writer while logical change
streaming is on.

Both pipeline modes publish change records to a managed data stream, which feeds the raw table and which
other applications can also subscribe to. `dms` uses the provider's managed migration service. `debezium`
uses the open-source Debezium engine, for teams that want its change-record format, snapshot controls and
connector options. Both have similar standing costs.

## Clarifications

### Session 2026-12-28

- Q: (User request) How should the submodules write to the raw tables? → A: Each submodule uses the
  simplest process possible to write the raw Iceberg tables. It provisions all infrastructure and
  applications needed for that, so the consumer supplies only the table bucket.
- Q: The platform's writer cannot pause at zero capacity while logical change streaming is on, and both
  pipeline tools need it. How is scale to zero handled with CDC on? → A: The writer idles at the lowest
  non-zero capacity. Reader instances outside the top two failover tiers still pause, and the README
  documents the limit and its cost.
- Q: One Iceberg table per source table, or one shared raw change-log table? → A: One shared raw change-log
  table per pipeline, with fixed columns and the row images stored as JSON, so source schema changes never
  break delivery.
- Q: (From `/iac.plan` research) The two tools emit different record layouts, and the simplest delivery
  path cannot reshape records. Must both modes share one column set? → A: No. Each mode keeps its native
  layout in fixed, documented columns, and the README publishes a per-mode view onto common field names
  (FR-016).
- Q: (From `/iac.plan` research) Direct delivery from managed Kafka needs a broker tier costing about
  USD 900 a month at minimum. Should `debezium` keep managed Kafka? → A: No. Replace Kafka with the
  standalone Debezium engine on serverless containers, writing to a managed data stream (about USD 90 to
  165 a month). Managed Kafka is out of scope for this release (FR-025 to FR-029).

## Problem Statement *(mandatory)*

### Current State

- The module (v0.1.0) provisions the cluster with logical change streaming off. Consumers who need CDC must
  change cluster parameters themselves. That change is a static parameter that needs a reboot, and the
  module would reset it on the next apply.
- No database user has the replication privilege. Creating one by hand conflicts with the module's
  credential principles: no credentials in state, and secrets generated and rotated by the provider.
- There is no guard against the main CDC failure mode. When a consumer stops reading, the replication slot
  keeps write-ahead log (WAL) on the cluster, storage grows without bound, and eventually writes stop.
- Teams that want change data in the lakehouse build their own pipelines from several services and custom
  code, each with different network, encryption and permission choices, and none with cost estimates or
  deployer permissions.

### Desired State

- A single `cdc_config` input on the root module turns CDC on in one of three modes. The modes share one
  database-side setup, so switching between a module-run pipeline and an external tool does not need a
  different database configuration.
- The database side is safe by default. A dedicated replication user has its credentials generated and
  rotated by the provider. The change stream covers only the tables the consumer lists. WAL retention for
  stalled consumers is capped, and alarms fire before the cap is reached.
- Choosing a pipeline mode and supplying a table bucket is enough to get a working pipeline. No manual
  steps, uploads or custom code are needed.
- Pipeline modes deliver raw, append-only change records to one raw change-log table. Each record carries
  the source table, operation type, row images and ordering metadata, so downstream jobs can rebuild
  current state or full history for any source table.
- Each pipeline submodule follows the module's contract: environment-driven defaults, encryption with the
  parent key, private networking, its own example and tests, cost estimate entries, and deployer permissions.

### Business Impact

- **Benefits**:
  - Analytics and event-driven consumers get near-real-time change data without load from repeated full
    extracts.
  - A standard, reviewed pipeline with no custom code replaces per-team custom builds, with consistent
    encryption, permissions and cost visibility.
  - A fixed raw table layout means source schema changes never stop the pipeline.
  - Teams that already run a CDC tool can still get a correctly configured database (`external` mode).
- **Risks if not implemented**:
  - Teams change cluster parameters outside the module, and the next apply reverts them, breaking their
    pipelines.
  - Unmonitored replication slots fill cluster storage and cause write outages.
  - Replication credentials end up in configuration or state.

## Infrastructure Requirements *(mandatory)*

### Functional Requirements

#### Mode Selection (root module)

- **FR-001**: The root module MUST accept a single `cdc_config` input whose `mode` is one of `none`
  (default), `external`, `dms` or `debezium`. Any other value MUST be rejected at plan time with a clear
  message. With `mode = "none"`, the module MUST create no CDC resources and MUST leave the cluster
  parameters exactly as in v0.1.0, so existing consumers see no plan changes.
- **FR-002**: For `dms` and `debezium`, `cdc_config` MUST require the identifier (ARN) of an existing
  managed table bucket. Plan MUST fail with a clear message when it is missing. For `none` and `external`,
  supplying a table bucket MUST be rejected as a conflicting setting. The table bucket is the only input a
  pipeline mode requires. Every other pipeline setting has a default.
- **FR-003**: For `dms` and `debezium`, the root module MUST call the matching pipeline submodule itself,
  passing the cluster, network, key and replication credential details. This follows the pattern the
  password rotator submodule uses (001/FR-019c). Each pipeline submodule MUST also be usable standalone, as a
  separate module call against a cluster from any source that meets FR-005 to FR-010.
- **FR-004**: Only one mode can be active on a cluster at a time. Switching from one pipeline mode to the
  other MUST remove the old pipeline, its replication slot and its pipeline resources, and MUST NOT delete
  any data already written to the table bucket.

#### Database Preparation (all modes except `none`)

- **FR-005**: The module MUST turn on logical change streaming in the cluster parameter group and set the
  related limits (replication slots, sender processes, WAL retention cap) to values that fit the selected
  mode. Because the parameter is static, the module MUST document that turning CDC on for an existing
  cluster takes effect at the next reboot. For UAT, Production and MissionCritical that reboot happens in
  the maintenance window (001/FR-010). For Baseline types it happens immediately.
- **FR-006**: With on-demand compute, turning CDC on MUST NOT change the consumer's capacity range or
  scale-down settings:
  - The cluster still scales down automatically when idle.
  - The writer, and readers in the top two failover tiers, idle at the lowest non-zero capacity, because the
    platform does not pause them while logical change streaming is on.
  - Readers in lower failover tiers still pause at zero.

  The README MUST document this limit and its monthly cost. The cost estimate (FR-032) MUST price the writer
  at the lowest non-zero capacity for idle hours when CDC is on. Turning CDC off MUST restore pausing at zero
  after the next reboot.
- **FR-007**: The module MUST create a dedicated replication database user with only the privileges CDC
  needs: replication, plus read access to the captured tables for the initial snapshot. The user MUST NOT
  be the master user. Its credential MUST be generated by the secret service and rotated through the
  password rotator submodule (001/FR-019a, 001/FR-019c), never as a module input or a value in state. If the
  CDC tool supports identity-token authentication, the module MAY use that instead. The plan phase decides
  which tool supports which method.
- **FR-008**: The module MUST create a publication covering the tables the consumer lists in `cdc_config`.
  Tables are listed by schema, by schema and table name, or as "all tables in the initial database". The
  default is every table in the schemas listed for the replication user, with `public` as the default
  schema. Changing the list MUST update the publication in place, through the initial SQL setup path
  (001/FR-016, the data API), and MUST be safe to re-run.
- **FR-009**: The module MUST set a cap on WAL kept for replication slots, so a stalled consumer cannot fill
  cluster storage. The default cap fits the environment type, and consumers can override it. When the cap is
  hit, the stalled slot is invalidated and the pipeline must restart from a new snapshot. The module MUST
  document this trade-off.
- **FR-010**: The module MUST create alarms, routed to the module's notification topic (001/FR-022), for:
  - replication slot lag (WAL kept by the oldest slot) above a warning threshold set below the FR-009 cap
  - transaction log storage use above a threshold
  - for pipeline modes, end-to-end pipeline lag and pipeline failure (FR-018)

  Alarms are on by default for Production and MissionCritical, opt-in for UAT, and off for Baseline types,
  following 001/FR-023.
- **FR-011**: In `external` mode, the module MUST allow database traffic from the security groups and
  network ranges the consumer lists for the CDC tool, reusing the cluster's existing ingress mechanism
  (001/FR-014). Nothing is admitted by default.
- **FR-012**: The root module MUST output, when CDC is on:
  - the CDC mode
  - the publication name
  - the replication user name and its secret ARN
  - the writer endpoint to replicate from (logical replication always reads from the writer)
  - for pipeline modes, the pipeline submodule's outputs (FR-020, FR-029)

#### Shared Pipeline Behavior (`dms` and `debezium`)

- **FR-013**: Each pipeline submodule MUST provision everything the pipeline needs, other than the table
  bucket and the consumer's existing network. That includes:
  - pipeline compute and the streaming or delivery stages
  - the namespace in the supplied bucket, and the raw change-log table, either created by the submodule or
    created automatically by the managed delivery service on first delivery
  - identity roles and policies
  - security groups
  - log destinations, metrics and alarms
  - any application artifacts the pipeline runs (FR-027)
  - the private service endpoints the pipeline needs to reach managed service APIs from private subnets

  The private endpoints are created by default and can be turned off when the network already provides
  them. After apply, the pipeline MUST be running and delivering records with no manual step.
- **FR-014**: Each pipeline MUST use the simplest available process to write the raw table:
  - only managed services, with no custom code (functions, jobs or containers) written or maintained in
    this module
  - the fewest components between the source and the raw table: direct managed delivery into the table
    bucket where the platform offers it, and at most one managed intermediate stage otherwise
  - no compaction, merge or deduplication compute run by the pipeline. Table maintenance is left to the
    table bucket's managed maintenance.

  The plan phase MUST record each component chosen, and why a simpler path was not available.
- **FR-015**: Each pipeline MUST capture an initial consistent snapshot of the listed tables, then stream
  ongoing changes with no gap or duplicate boundary between the two phases. Consumers can choose
  "changes only" to skip the initial snapshot.
- **FR-016**: Each pipeline MUST write raw change records to a single raw change-log table:
  - one table per pipeline, in a namespace the submodule creates (default: derived from `name_prefix`,
    overridable), with a default table name the consumer can override
  - append-only, so updates and deletes are new records; the pipeline never rewrites a record it already
    wrote
  - a fixed, documented column set per mode. Each mode keeps its tool's native change-record layout, because
    the simplest delivery path (FR-014) cannot reshape records. Each mode's columns MUST cover these fields:
    - source schema name and source table name
    - operation type (insert, update, delete, snapshot read), in the tool's own codes
    - row image after the change, as a key-value map or JSON
    - row image or key before the change, as a key-value map or JSON, where the source provides it
    - source commit timestamp
    - a monotonically increasing source log position
    - capture timestamp
  - the README MUST publish, for each mode, the column mapping to the fields above and a ready-to-use view
    definition that projects the mode's raw table onto common field names and operation codes, so
    downstream jobs can be written once against the view whichever mode produced the data
  - partitioned by time at a granularity that suits append-only queries
- **FR-017**: Because row images are stored as key-value maps or JSON in fixed columns, schema changes on captured tables,
  such as an added, dropped or retyped column, MUST NOT stop the pipeline or need a change to the raw table.
  New columns MUST appear in the row images of later records. Adding a table to the publication (FR-008)
  MUST make its records appear in the same raw table with no pipeline change.
- **FR-018**: Each pipeline MUST run in the cluster's private subnets with its own security group. That
  group MUST be the only CDC source the cluster's security group admits. Pipeline components MUST NOT be
  publicly reachable. Each pipeline MUST publish metrics for throughput, end-to-end lag (source commit to
  raw-table commit) and errors. It MUST export its logs to a log destination it creates, encrypted with the
  parent key, with retention following the environment type (001/FR-021). Records the pipeline cannot
  deliver MUST go to an error destination the submodule creates, encrypted with the parent key, never
  silently dropped.
- **FR-019**: Each pipeline MUST be granted only the permissions it needs:
  - write to the specific namespace and table in the supplied bucket
  - read the replication user's secret
  - use the parent key
  - write its own logs, metrics and error destination

  It MUST have no permission on any other table bucket, namespace or secret.
- **FR-020**: Each pipeline submodule MUST output its pipeline identifiers, its security group ID, its raw
  table's namespace and name, its log destination and its error destination.
- **FR-021**: Destroying a pipeline (setting `mode` back to `none` or `external`, or removing the submodule)
  MUST drop its replication slot from the database, so no orphaned slot keeps WAL. It MUST leave the
  namespace and raw table in the table bucket in place, unless the consumer opts into removing them.

#### `dms` Pipeline Submodule

- **FR-022**: The `dms` submodule MUST provision a managed database migration service pipeline, with the
  cluster as the source through the replication user and publication. The target is the raw change-log
  table (FR-016), reached by the simplest path (FR-014). If the migration service cannot write to the table
  bucket directly, the submodule adds one managed streaming or delivery stage that can.
- **FR-023**: Pipeline capacity MUST follow the environment type:
  - Baseline types: the smallest capacity, or on-demand capacity that scales down when idle where the
    service offers it, in a single availability zone
  - UAT: single-zone, sized from the cluster's size category
  - Production and MissionCritical: multi-zone, with automatic failover of the pipeline itself

  Consumers can override the capacity.
- **FR-024**: The `dms` submodule MUST resume after a pipeline restart or failover from its last confirmed
  source position, without a new initial snapshot, as long as the replication slot is still valid (FR-009).

#### `debezium` Pipeline Submodule

- **FR-025**: The `debezium` submodule MUST provision:
  - the Debezium engine for PostgreSQL, run as its standalone server application from the project's
    published container image at an explicit pinned version, on serverless container compute in the
    cluster's private subnets
  - a managed data stream, owned by the submodule and encrypted with the parent key, that receives the
    change events of all captured tables in the record layout of FR-016
  - managed delivery from that stream to the raw change-log table (FR-016), by the simplest path (FR-014)

  The engine is configured only through the published image's settings. The module builds no custom image
  and contains no application code.
- **FR-026**: Stream retention MUST let delivery, or another subscriber, catch up after an outage. The
  default is 24 hours for Baseline types and 7 days for UAT and above, and consumers can override it. The
  engine's container capacity MUST follow the environment type, as in FR-023. Exactly one engine instance
  runs at a time, because a replication slot has one reader. For Production and MissionCritical, it is
  restarted automatically, in another availability zone if needed, after a failure.
- **FR-027**: The submodule MUST make the pinned engine image available to the container service without
  internet access from the private subnets: it pulls through a registry cache in the same account and
  region. The consumer uploads and builds nothing. Updating the version MUST be a deliberate input change.
  The engine's source position (offsets) MUST persist across restarts and redeployments without extra
  storage infrastructure where the engine supports it, so a restart never triggers a new initial snapshot.
  The engine MUST pick up the rotated replication credential (FR-007) before the previous credential
  expires, with no manual step.
- **FR-028**: The data stream MUST let consumers list extra subscribers (identity principals) that may read
  it. This supports event-driven uses alongside the raw table. No extra subscribers are allowed by default,
  and subscribers get read-only access to the CDC stream only.
- **FR-029**: The `debezium` submodule MUST also output the data stream's name and ARN, and the engine's
  service identifier.

#### Module Contract and Companions

- **FR-030**: Both pipeline submodules MUST follow the template's interface pattern (001/FR-028). Their
  inputs are `name_prefix`, `tags`, `data_tags`, `environment_type` and typed config objects with validation.
  Their outputs are limited to what composition needs.
- **FR-031**: `modules/deployer` MUST grant exactly the permissions needed to plan, apply and destroy each
  CDC mode, including both pipeline submodules (Principle X).
- **FR-032**: `modules/cost-estimation` MUST estimate the monthly cost of each CDC mode and itemize:
  - for all modes except `none`: the writer at the lowest non-zero capacity during idle hours (FR-006), the
    replication user's secret and its rotation, extra WAL storage, and extra log ingestion
  - for `dms`: pipeline capacity, the intermediate stage (if any), private service endpoints, and
    table-bucket storage and requests from a consumer-supplied expected change rate
  - for `debezium`: container compute, the data stream (hourly, ingest and retention), managed delivery,
    the registry cache, private service endpoints, and table-bucket storage and requests
- **FR-033**: Each pipeline submodule MUST have its own example and its own plan-only test. The root module
  MUST have plan-only tests for every mode, including the plan-time rejection cases in FR-001 and FR-002.

### Non-Functional Requirements

#### Performance

- End-to-end lag, from source commit to a queryable record in the raw table, is under 10 minutes at the 95th
  percentile at sustained change rates up to 1,000 row changes per second. This applies to both pipeline
  modes at the default Production capacity. The managed delivery stage's commit interval is most of that
  lag, and consumers can tune it down to the platform minimum.
- The `debezium` engine publishes a change to the data stream within 5 seconds of commit at the 95th
  percentile, for subscribers that read the stream directly. The same applies to `dms`.
- An initial snapshot of a 100 GB set of captured tables completes within 6 hours at default Production
  capacity, without holding locks that block application writes for more than a few seconds.
- CDC adds no more than 10% writer CPU load over the same workload with CDC off, measured at 1,000 row
  changes per second.
- A pipeline mode reaches the running and delivering state within 45 minutes of the start of apply, not
  counting the cluster's own provisioning time.

#### Availability

- Pipeline availability follows the environment type: best effort for Baseline types and UAT, and multi-zone
  with automatic recovery for Production and MissionCritical (FR-023, FR-026).
- A cluster writer failover (001, at most 60 seconds) does not lose committed changes. Any duplicates can be
  removed downstream using the source log position (FR-016). The pipeline reconnects automatically within
  5 minutes of the new writer becoming available.
- A pipeline outage shorter than the WAL retention cap (FR-009) and the data stream's retention (FR-026)
  recovers without a new initial snapshot.

#### Security

- All change data the module stores is encrypted at rest with the parent module's customer-managed key: in
  the data stream, pipeline storage, error destinations and logs. The
  table bucket's own encryption is the consumer's choice. Every hop uses TLS 1.2 or later in transit.
- No pipeline component is publicly reachable, and no network ingress is created unless the consumer lists
  a source (FR-011, FR-028).
- The replication credential is never in configuration, state, plan output or runner disk (Principle VIII).
- Every identity policy names specific resources: the bucket ARN plus namespace and table, the secret ARN,
  the key ARN and stream ARNs. No wildcard data-plane actions.

#### Scalability

- Pipeline capacity scales from Baseline minimums to at least 10,000 row changes per second through
  configuration, without replacing the pipeline or re-running the initial snapshot.
- Up to 500 captured tables per cluster, all delivered to the one raw table.
- The data stream in both pipeline modes supports adding subscribers without changes to the pipeline.

## Service Level Objectives (SLOs) *(mandatory)*

- **Freshness (Production and MissionCritical, pipeline modes)**: 95% of change records are queryable in the
  raw table within 10 minutes of source commit. Measured from the pipeline lag metric over a rolling 30-day
  window.
- **Completeness**: 100% of committed changes to captured tables appear in the raw table. Verified by a
  reconciliation drill after a forced writer failover. The drill compares row counts and key sets between
  the source and a current-state view rebuilt from the raw table.
- **Pipeline availability (Production and MissionCritical)**: the pipeline is running and within its
  freshness target 99.5% of the time over a rolling 30-day window.
- **Storage safety**: 0 write outages caused by WAL kept for replication slots. The slot-lag alarm fires
  before the WAL cap is reached in 100% of stall drills.
- **Credential rotation**: 100% of scheduled rotations of the replication credential succeed, and the
  pipeline keeps running through each rotation.
- **Undeliverable records**: 0 records silently dropped. Every record the pipeline cannot deliver appears in
  the error destination.

## Cost Constraints *(mandatory)*

### Budget

- **CDC floor, all modes except `none`, on-demand compute**: because the writer cannot pause at zero with
  CDC on (FR-006), an idle CDC-enabled cluster costs the lowest non-zero capacity around the clock, about
  USD 45 per month in the primary region. This replaces the near-zero idle compute cost in 001. The README
  MUST state this figure.
- **`external`**: added cost under USD 50 per month, including the CDC floor, the replication secret and its
  rotation, and small extra WAL storage. The consumer's own tool is not counted.
- **`dms`, Baseline types**: under USD 120 per month for the CDC floor plus the pipeline, at idle or low
  change rates, not counting table-bucket storage.
- **`debezium`, Baseline types**: under USD 120 per month for the CDC floor, container compute and the
  data stream, at idle or low change rates, not counting private service endpoints or table-bucket
  storage. Endpoints add about USD 75 per month if the submodule creates them (FR-013).
- **UAT, Production and MissionCritical**: no fixed cap. `modules/cost-estimation` reports expected monthly
  cost per component before apply, from the consumer-supplied expected change rate and captured data size.

### Cost Optimization

- Baseline types use the smallest pipeline and container capacity, in a single zone, with on-demand or
  scale-down capacity where the service offers it.
- With CDC on, on-demand clusters still scale down to the lowest non-zero capacity when idle, and readers
  outside the top two failover tiers still pause at zero (FR-006).
- The WAL retention cap (FR-009) bounds extra cluster storage cost from stalled consumers.
- Stream retention defaults are short for Baseline types (FR-026).
- Managed direct delivery and no pipeline-run compaction or merge compute (FR-014) keep the component count,
  and the standing cost, to a minimum. Raw records are written in Iceberg's compressed columnar format.

## Compliance Requirements *(include if applicable)*

### Regulatory Frameworks

No specific framework is mandated. CDC copies database contents into another store, so the README MUST
state that the raw table and, for both pipeline modes, the data stream fall under the same data classification
as the cluster. Consumers under SOC 2, HIPAA or PCI-DSS are responsible for the table bucket's access policy
and encryption, which this module does not manage.

### Data Requirements

- Change data stays in the cluster's region. The table bucket MUST be in the same region and account as the
  pipeline, or plan fails with a clear message. Cross-account buckets are out of scope.
- Data tags (`data_tags`) are applied to every pipeline resource that holds change data: the streaming
  cluster, pipeline storage, error destinations, log destinations, and the namespace and raw table the
  submodule creates.
- Only listed tables are captured (FR-008), so consumers can leave sensitive tables out. Column-level
  filtering and masking are out of scope.

## Success Criteria *(mandatory)*

### Code Validation

- [x] Format, validate, lint and documentation-generation checks pass for the root module, both pipeline
      submodules and their examples.
- [ ] Plan-only tests pass for each of these cases, and each test checks one concern:
  - `mode = "none"`, with no plan diff against v0.1.0 defaults
  - `external`
  - `dms` and `debezium`, both from the root module and standalone, with only the table bucket supplied
  - every environment type for each pipeline mode
  - a table list given by schema, by table, and as all tables
  - an on-demand Baseline cluster with CDC on keeps its capacity range and scale-down settings unchanged
  - a missing table bucket for a pipeline mode, a table bucket given for `external`, and an unknown mode
- [ ] Every CDC resource carries the common and module metadata tags. Every resource holding change data
      also carries the data tags.

### Security Validation

- [x] The security scan reports no high or critical findings for the new submodules. Any skipped check is
      documented with its reason.
- [ ] No replication credential appears in Terraform state, plan output or runner files.
- [ ] Pipeline identity policies name only the supplied bucket, namespace and raw table, the replication
      secret, the parent key and the pipeline's own log, error, and stream resources.
- [ ] With default inputs, no pipeline component has public reachability, and the cluster admits CDC traffic
      only from the pipeline's security group.
- [ ] The deployer permission set is enough for a full apply and destroy of each mode, and nothing more.

### Performance Validation

- [ ] In an applied Production-type example of each pipeline mode, a sustained load of 1,000 row changes
      per second for 30 minutes keeps the 95th-percentile end-to-end lag under 10 minutes.
- [ ] For each mode, the README's view over the raw table returns the common field names and operation
      codes for sample records, and its column mapping matches the delivered table.
- [ ] An insert, update and delete on a captured table each appear in the raw table as a record with the
      correct source table, operation type, row images and ordering metadata, within the freshness target.

### Operational Validation

- [ ] Applying each pipeline example with only a table bucket supplied gives a running pipeline that
      delivers records, with no manual step before or after apply.
- [ ] The pipeline submodules contain no custom function, job or container code. Every component is a
      managed service or the pinned, unmodified Debezium Server image.
- [ ] In an applied Baseline example with CDC on and no load, the writer settles at the lowest non-zero
      capacity, and the cost estimate matches that idle cost.
- [ ] A stall drill (pipeline stopped) fires the slot-lag alarm before the WAL cap is reached, and the
      cluster stays writable.
- [ ] A forced writer failover during load produces no missing changes in the reconciliation check.
- [ ] Rotating the replication credential on demand does not stop the pipeline for longer than the
      freshness target.
- [ ] Adding, dropping and retyping a column on a captured table, and adding a new table to the capture list,
      all keep the pipeline running. The changes show in the JSON row images of later records without any
      change to the raw table.
- [ ] In an applied `debezium` example, forcing a redeployment of the engine resumes from the stored
      source position with no new initial snapshot, and a credential rotation followed by a redeployment
      keeps the pipeline running.
- [ ] Switching `mode` from a pipeline mode to `none` removes the replication slot and pipeline resources,
      leaves the raw table in place, and a second plan shows no changes.
- [x] The cost estimate output itemizes each billable component of the selected mode, including the CDC
      floor.

## Assumptions *(include if making assumptions)*

- The target cloud is AWS, in regions where the managed migration service, serverless containers, the
  managed data stream and its direct table delivery, the registry cache and managed table buckets are all
  available. The plan phase confirms regional availability, and the README lists unsupported regions.
- The consumer creates the managed table bucket beforehand, in the same account and region, and manages its
  access policy and maintenance settings. The deploying identity can create namespaces and tables in it.
- The consumer supplies the existing private network (001). Pipeline submodules create the private service
  endpoints they need in it (FR-013), unless that is turned off.
- The mode names `dms` and `debezium` are consumer-facing input values the user requested. The managed
  services behind them, and the delivery path to the raw table, are chosen in the plan phase under FR-014.
- "Raw Iceberg files" means one append-only raw change-log table per pipeline, with row images as JSON
  (FR-016). Building typed or current-state (merged) tables per source table is a downstream concern.
- The `debezium` submodule always creates its own data stream. Using an existing stream is out of scope for
  this release.
- The replication user authenticates with a password from the secret service, rotated by the existing
  password rotator submodule, unless the plan phase confirms the CDC tool supports identity tokens
  (FR-007).
- Captured tables have a primary key, or a replica identity the consumer has set. Tables without one are
  captured for inserts only, and the module documents this.
- Logical replication reads from the writer instance, so readers do not take part in CDC.
- The platform keeps the writer, and readers in the top two failover tiers, from pausing at zero while
  logical change streaming is on. This is documented behavior of the managed database service, not
  something the module can change.

## Out of Scope *(include if explicitly excluding items)*

- Creating, deleting or configuring the managed table bucket, its access policy or its maintenance settings.
- Creating the private network or subnets.
- Pausing the writer at zero capacity while CDC is on (FR-006).
- Managed Kafka, or any Kafka-compatible streaming cluster, in either pipeline mode. A Kafka-based
  `debezium` variant may follow in a later release if a consumer needs Kafka itself.
- Typed per-source-table tables, merged or current-state tables, deduplication jobs, and downstream
  transformations.
- Column-level filtering, masking or tokenization of change data.
- Cross-region or cross-account delivery of change data.
- CDC of DDL statements as events. Schema changes show only through the JSON row images (FR-017).
- Running two pipeline modes on the same cluster at once.

## Dependencies *(include if external dependencies exist)*

- `001-aurora-postgresql-cluster` (v0.1.0): the cluster, parameter groups, key, notification topic, initial
  SQL setup path and password rotator submodule.
- A consumer-supplied managed table bucket in the same account and region (`dms` and `debezium`).
- The Debezium Server container image, at a pinned published version, from its public registry
  (`debezium`).
- `terraform-aws-cicdrole`, for the CI/CD role that the deployer policies attach to.
- The cloud provider's pricing API, for cost estimation.

## Notes

- Mode-to-component summary for planning:
  - `external` = database preparation only (FR-005 to FR-012)
  - `dms` = database preparation + `modules/cdc-dms` (FR-013 to FR-024)
  - `debezium` = database preparation + `modules/cdc-debezium` (FR-013 to FR-021, FR-025 to FR-029)

  The submodule names are provisional.
- **Revision 1 (2026-12-28)**: the user asked for the simplest process to write the raw tables, for each
  submodule to provision all infrastructure and applications, and for the cluster to still scale to zero
  with CDC on. Research showed that the platform does not pause the writer at zero while logical change
  streaming is on. The user chose the lowest non-zero capacity as the floor (FR-006) and one shared raw
  change-log table (FR-016, FR-017). FR-013 and FR-014 were added. The freshness target moved from 5 to
  10 minutes because managed direct delivery has a minimum commit interval of about 5 minutes. Cost
  budgets now include the CDC floor.
- Open technical questions for `/iac.plan` research, judged against FR-014:
  - `dms`: whether the migration service writes to the table bucket directly, or through one managed stream
    stage. Candidates are a managed data stream with direct streaming-table delivery, or a managed delivery
    stream. Also how its native change-record format maps onto the fixed FR-016 columns without custom
    code.
  - `debezium`: which Debezium settings (topic routing, timestamp conversion) produce the FR-016 layout
    with no custom code
  - identity-token support for the replication user in each tool (FR-007)
  - how the engine stores offsets and picks up rotated credentials without extra infrastructure (FR-027)
- The database service also offers a preview, fully managed integration that replicates into table buckets.
  It is not used here: the user asked for the two named pipeline tools and for raw append-only change
  records. It may be worth a later `managed` mode once it is generally available.
- **Revision 2 (2026-12-28)**: after `/iac.plan` research, the user approved mode-specific raw columns.
  FR-016 now requires per-mode fixed columns that cover the same fields, plus a per-mode view in the
  README. FR-013 allows the managed delivery service to create the raw table. FR-017 and the success
  criteria were updated to match.
- **Revision 3 (2026-12-28)**: the user approved replacing managed Kafka in the `debezium` mode. MSK
  Express brokers, the only broker type with direct table delivery, cost about USD 900 a month at minimum.
  The mode now runs Debezium Server on serverless containers and writes to a managed data stream, the same
  delivery path as `dms`. FR-025 to FR-029, the cost budget, NFRs, Assumptions, Out of Scope and
  Dependencies were updated.
