package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// External mode: the cluster is prepared for a CDC tool the consumer runs; no pipeline is deployed
func TestTerraformCdcExternalExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "cdc-external", "cdcx", nil)

	assert.Contains(t, plan, `"rds.logical_replication"`)
	assert.Contains(t, plan, `"max_slot_wal_keep_size"`)
	assert.Contains(t, plan, `module.main.aws_secretsmanager_secret.password_user["cdc_replicator"] will be created`)
	assert.Contains(t, plan, `module.main.aws_secretsmanager_secret_rotation.password_user["cdc_replicator"] will be created`)
	assert.Contains(t, plan, "module.main.aws_vpc_security_group_ingress_rule.cdc_from_security_groups[0] will be created")
	assert.Contains(t, plan, `GRANT rds_replication TO \"cdc_replicator\";`)
	assert.Contains(t, plan, `ALTER PUBLICATION \"cdcx`)
	// Scale to zero is left configured; Aurora holds the writer at 0.5 ACU itself
	assert.Regexp(t, `min_capacity\s+= 0`, plan)

	assert.NotContains(t, plan, "module.main.module.cdc_dms")
	assert.NotContains(t, plan, "module.main.module.cdc_debezium")
	assert.NotContains(t, plan, "aws_kinesis_stream")
}
