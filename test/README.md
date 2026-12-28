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

Mock-provider tests that need no AWS credentials live in `../tests` and run with `make test-unit`
(`terraform test`). The CDC submodules are tested standalone there (`tests/cdc_dms.tftest.hcl`,
`tests/cdc_debezium.tftest.hcl`).
