package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// DMS mode: replication instance and task, shared Kinesis delivery to the raw table
func TestTerraformCdcDmsExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "cdc-dms", "cdcd", nil)

	assert.Contains(t, plan, "module.main.module.cdc_dms[0].aws_dms_replication_instance.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].aws_dms_replication_task.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].module.delivery.aws_kinesis_stream.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].module.delivery.awscc_kinesis_channel.this[0] will be created")
	assert.Contains(t, plan, "module.main.aws_vpc_security_group_ingress_rule.cdc_from_pipeline[0] will be created")
	assert.Regexp(t, `replication_instance_class\s+= "dms\.t3\.small"`, plan)
	assert.Regexp(t, `migration_type\s+= "full-load-and-cdc"`, plan)
	assert.Contains(t, plan, `"cdc_raw_dms"`)
	assert.NotContains(t, plan, "module.main.module.cdc_debezium")

	// Credentials are referenced by secret ARN, never planned as values
	assert.NotRegexp(t, `(?m)^\s+\+ password\s+= "`, plan)
}
