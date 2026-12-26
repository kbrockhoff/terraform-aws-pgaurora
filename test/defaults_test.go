package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// Development defaults: one serverless writer that scales to zero, and nothing optional
func TestTerraformDefaultsExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "defaults", "def", nil)

	assert.Contains(t, plan, "module.main.aws_rds_cluster.main[0] will be created")
	assert.Contains(t, plan, `module.main.aws_rds_cluster_instance.main["01"] will be created`)
	assert.NotContains(t, plan, `module.main.aws_rds_cluster_instance.main["02"]`)
	assert.Regexp(t, `instance_class\s+= "db\.serverless"`, plan)
	assert.Regexp(t, `min_capacity\s+= 0`, plan)
	assert.Regexp(t, `manage_master_user_password\s+= true`, plan)

	assert.NotContains(t, plan, "terraform_data.setup")
	assert.NotContains(t, plan, "aws_serverlessapplicationrepository_cloudformation_stack")
	assert.NotContains(t, plan, "aws_secretsmanager_secret.password_user")
	assert.NotContains(t, plan, "aws_cloudwatch_metric_alarm")
	assert.NotContains(t, plan, "aws_db_event_subscription")
	assert.NotContains(t, plan, "aws_sns_topic.alarms")
}
