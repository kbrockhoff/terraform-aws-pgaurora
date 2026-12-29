package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// DMS mode: replication instance and task, Kinesis then Firehose with a Lambda transform to the raw table
func TestTerraformCdcDmsExample(t *testing.T) {
	t.Parallel()

	plan, planJSON := planDir(t, "examples/cdc-dms", "cdcd", nil)

	assert.Contains(t, plan, "module.main.module.cdc_dms[0].aws_dms_replication_instance.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].aws_dms_replication_task.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].module.delivery.aws_kinesis_stream.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].module.delivery.aws_kinesis_firehose_delivery_stream.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_dms[0].module.delivery.aws_lambda_function.transform[0] will be created")
	assert.NotContains(t, plan, "module.main.module.cdc_dms[0].module.delivery.awscc_kinesis_channel")
	assert.Contains(t, plan, "module.main.aws_vpc_security_group_ingress_rule.cdc_from_pipeline[0] will be created")
	assert.Regexp(t, `replication_instance_class\s+= "dms\.t3\.small"`, plan)
	assert.Regexp(t, `migration_type\s+= "full-load-and-cdc"`, plan)
	assert.Contains(t, plan, `"cdc_raw_dms"`)
	assert.NotContains(t, plan, "module.main.module.cdc_debezium")

	// Credentials are referenced by secret ARN, never planned as values
	assertNoSecrets(t, plan, planJSON)
}

// modules/cdc-dms called on its own (test/fixtures/cdc-dms-standalone): the submodule works without the root module
func TestTerraformCdcDmsStandalone(t *testing.T) {
	t.Parallel()

	plan, planJSON := planDir(t, "test/fixtures/cdc-dms-standalone", "cdcds", nil)

	assert.Contains(t, plan, "module.cdc_dms.aws_dms_replication_instance.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.aws_dms_replication_task.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.aws_dms_endpoint.source[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.aws_dms_endpoint.target[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.terraform_data.slot_record[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.module.delivery.aws_kinesis_stream.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.module.delivery.aws_kinesis_firehose_delivery_stream.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_dms.module.delivery.aws_lambda_function.transform[0] will be created")
	assert.NotContains(t, plan, "module.cdc_dms.module.delivery.awscc_kinesis_channel")
	assert.Contains(t, plan, `"cdc_raw_dms"`)
	assertNoSecrets(t, plan, planJSON)
}
