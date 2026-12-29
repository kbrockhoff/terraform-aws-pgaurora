package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// Debezium mode: Debezium Server on ECS Fargate, shared Kinesis delivery to the raw table
func TestTerraformCdcDebeziumExample(t *testing.T) {
	t.Parallel()

	plan, planJSON := planDir(t, "examples/cdc-debezium", "cdcz", nil)

	assert.Contains(t, plan, "module.main.module.cdc_debezium[0].aws_ecs_service.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_debezium[0].aws_ecs_task_definition.this[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_debezium[0].aws_ecr_pull_through_cache_rule.quay[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_debezium[0].aws_scheduler_schedule.redeploy[0] will be created")
	assert.Contains(t, plan, "module.main.module.cdc_debezium[0].module.delivery.awscc_kinesis_channel.this[0] will be created")
	assert.Regexp(t, `deployment_maximum_percent\s+= 100`, plan)
	assert.Contains(t, plan, `"cdc_raw_debezium"`)
	assert.Contains(t, plan, `CREATE SCHEMA IF NOT EXISTS \"debezium_cdc\"`)
	assert.NotContains(t, plan, "module.main.module.cdc_dms")

	// The task definition carries secret references only
	assert.NotContains(t, plan, `DEBEZIUM_SOURCE_DATABASE_PASSWORD\",\"value`)
	assertNoSecrets(t, plan, planJSON)
}

// modules/cdc-debezium called on its own (test/fixtures/cdc-debezium-standalone): the submodule works without the root module
func TestTerraformCdcDebeziumStandalone(t *testing.T) {
	t.Parallel()

	plan, planJSON := planDir(t, "test/fixtures/cdc-debezium-standalone", "cdczs", nil)

	assert.Contains(t, plan, "module.cdc_debezium.aws_ecs_service.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_debezium.aws_ecs_task_definition.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_debezium.aws_ecr_pull_through_cache_rule.quay[0] will be created")
	assert.Contains(t, plan, "module.cdc_debezium.aws_scheduler_schedule.redeploy[0] will be created")
	assert.Contains(t, plan, "module.cdc_debezium.module.delivery.aws_kinesis_stream.this[0] will be created")
	assert.Contains(t, plan, "module.cdc_debezium.module.delivery.awscc_kinesis_channel.this[0] will be created")
	assert.Contains(t, plan, `"cdc_raw_debezium"`)
	assertNoSecrets(t, plan, planJSON)
}
