# Specification Quality Checklist: Change Data Capture (CDC) Support

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-12-28
**Infrastructure**: [spec.md](../spec.md)

## Content Quality

- [x] No implementation details (cloud providers, specific tools)
- [x] Focused on infrastructure capabilities and business needs
- [x] Written for both technical and non-technical stakeholders
- [x] All mandatory sections completed

## Requirement Completeness

- [x] No [NEEDS CLARIFICATION] markers remain
- [x] Requirements are testable and unambiguous
- [x] Success criteria are measurable
- [x] Success criteria use generic infrastructure terms (no cloud-specific service names)
- [x] SLOs are clearly defined with measurement methods
- [x] Cost constraints are documented
- [x] Compliance requirements identified (if applicable)
- [x] Scope is clearly bounded
- [x] Dependencies and assumptions identified

## Infrastructure Readiness

- [x] All functional requirements have clear success criteria
- [x] Non-functional requirements (performance, availability, security, scalability) defined
- [x] Infrastructure meets measurable outcomes defined in Success Criteria
- [x] No implementation details leak into specification

## Notes

- Iteration 1: all items pass.
- Accepted exception to "no specific tools": the user's request names the Debezium connector, a
  Kafka-compatible streaming platform and the Iceberg table format as requirements, and `dms` and `debezium`
  are consumer-facing mode values. They stay in the spec as requirements. All cloud services are described
  generically (managed migration service, managed table bucket, managed connector runtime).
- No clarification markers were needed. Defaults were chosen for: the `debezium` submodule always owns its
  Kafka cluster, initial snapshot plus ongoing changes by default, and a password-based replication user
  rotated by the existing rotator. Each is recorded in Assumptions; revisit with `/iac.clarify` if any is
  wrong.
- Iteration 2 (Revision 1, 2026-12-28): all items still pass after the update. The user's answers are
  recorded under Clarifications: lowest non-zero writer capacity as the CDC floor, and one shared raw
  change-log table. The new FR-013, FR-014 and FR-006 are each covered by an Operational or Code Validation
  criterion.
- The user's "still scale to zero with CDC on" request is met only in part, because the platform does not
  pause the writer while logical change streaming is on. The spec states the limit (FR-006, Out of Scope)
  and its cost.
- Open technical questions are deferred to `/iac.plan` research (spec Notes).
- Iteration 3 (Revisions 2 and 3, 2026-12-28): all items still pass. Mode-specific raw columns (FR-016)
  and Debezium Server with a managed data stream in place of managed Kafka (FR-025 to FR-029) are covered by
  new Operational Validation criteria. The `debezium` budget is now under USD 120, not counting endpoints.
