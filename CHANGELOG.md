# Changelog

## [0.2.0](https://github.com/kbrockhoff/terraform-aws-pgaurora/compare/v0.1.0...v0.2.0) (2026-12-29)


### ⚠ BREAKING CHANGES

* **cdc:** the module now requires the hashicorp/awscc provider (>= 1.112); consumers must configure provider "awscc" {} even with CDC off.

### Features

* **cdc:** add change data capture with external, dms and debezium modes ([9987e86](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/9987e86a1a83cea9a1ae0f682c87af389f65cf98))
* **cdc:** add change data capture with external, dms and debezium modes ([9fde7ff](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/9fde7ff431351534a8569509aec59b7f95f7a79f))
* **cdc:** deliver DMS through Firehose, drop module VPC endpoints, seed SCRAM passwords ([177ee24](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/177ee24afedb3f25963db5e8045c8a94b07d4e65))


### Bug Fixes

* **cdc:** address PR [#3](https://github.com/kbrockhoff/terraform-aws-pgaurora/issues/3) review findings ([ed8b228](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/ed8b2282cef7f78cd4b75a9042642b105b35d533))
* **cdc:** reject duplicate external source groups by validation ([c155cdf](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/c155cdf4718080356d15fad60dab4b345be6fa24))

## 0.1.0 (2026-12-26)


### ⚠ BREAKING CHANGES

* cluster_config.skip_final_snapshot is removed; use keep_final_snapshot.
* **cost-estimation:** cost_breakdown no longer has a cloudwatch_metrics key; the module publishes no custom metrics.

### Features

* Aurora PostgreSQL cluster module MVP ([6d0d675](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/6d0d675b9e9e96abfbd226219842676a4277594f))
* **cost-estimation:** price Aurora PostgreSQL cluster resources ([8f8e2b6](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/8f8e2b6bbb9160b5d00f9d76a7365afc3bcf0f3e))
* **examples:** add snapshot-restore example ([40f8b26](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/40f8b26aee8aa6a3677d5febbb8e28737a620267))
* implement Aurora PostgreSQL cluster module MVP ([ece4c93](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/ece4c93761ce2bdc181873cf4c86a6dfea9fbf3b))
* keep_final_snapshot flag that protects the KMS key ([741fd31](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/741fd310bebf350cef57656864949cf6a735c870))


### Bug Fixes

* address CodeRabbit review findings on PR [#1](https://github.com/kbrockhoff/terraform-aws-pgaurora/issues/1) ([b8d3b8d](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/b8d3b8de47cebec44ed47f802a77aa1e30660f7e))
* **deployer:** add actions missing from current implementation ([db267a4](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/db267a46cee4c61b1b4031b1fb92945e898c1381))
* **deployer:** scope permissions verified by a live sandbox apply/destroy ([9beebe6](https://github.com/kbrockhoff/terraform-aws-pgaurora/commit/9beebe6076543ce95aa22880fce616700a0db85e))

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
