# Tests

Only runs `terraform plan` to keep tests fast. Recommend running `terraform apply` after to ensure resources are created.

| Test | Example | Make target |
|------|---------|-------------|
| `TestTerraformDefaultsExample` | `defaults` | `test-defaults` |
| `TestTerraformCompleteExample`, `TestEnabledFalse` | `complete` | `test-complete`, `test-enabled-false` |
| `TestTerraformCdcNone` | `defaults` (CDC off adds nothing) | `test` |
| `TestTerraformCdcExternalExample` | `cdc-external` | `test-cdc-external` |
| `TestTerraformCdcDmsExample` | `cdc-dms` | `test-cdc-dms` |
| `TestTerraformCdcDebeziumExample` | `cdc-debezium` | `test-cdc-debezium` |
| `TestTerraformCdcDmsStandalone` | `test/fixtures/cdc-dms-standalone` (`modules/cdc-dms` alone) | `test` |
| `TestTerraformCdcDebeziumStandalone` | `test/fixtures/cdc-debezium-standalone` (`modules/cdc-debezium` alone) | `test` |

The CDC tests also check the plan JSON (`terraform show -json`) for credentials planned as values.
The standalone fixtures use placeholder ARNs for the source cluster, KMS key and table bucket, so they
are planned only, never applied.

Plan-only `terraform test` files live in `../tests` and run with `make test-unit`. They use real
providers, so they need an AWS session too; overrides stand in only for fixtures that cannot exist
in the account (made-up subnets, VPC, route tables and snapshots, the placeholder account ID) and
for computed values the assertions check. The CDC submodules are tested standalone there (`tests/cdc_dms.tftest.hcl`,
`tests/cdc_debezium.tftest.hcl`).
