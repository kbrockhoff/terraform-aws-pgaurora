package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// Production with users, extensions, audit logging and alarms
func TestTerraformCompleteExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "complete", "comp", nil)

	assert.Contains(t, plan, `module.main.aws_rds_cluster_instance.main["01"] will be created`)
	assert.Contains(t, plan, `module.main.aws_rds_cluster_instance.main["02"] will be created`)
	assert.NotContains(t, plan, `module.main.aws_rds_cluster_instance.main["03"]`)
	assert.Regexp(t, `storage_type\s+= "aurora\-iopt1"`, plan)
	assert.Regexp(t, `deletion_protection\s+= true`, plan)

	assert.Contains(t, plan, `module.main.aws_cloudwatch_metric_alarm.cpu["01"] will be created`)
	assert.Contains(t, plan, "module.main.aws_cloudwatch_metric_alarm.replica_lag[0] will be created")
	assert.Contains(t, plan, "module.main.aws_db_event_subscription.cluster[0] will be created")
	assert.Contains(t, plan, "module.main.aws_db_event_subscription.instances[0] will be created")
	assert.Contains(t, plan, "module.main.aws_sns_topic.alarms[0] will be created")

	assert.Contains(t, plan, "module.main.terraform_data.setup[0] will be created")
	assert.Contains(t, plan, "module.main.module.password_rotator.aws_serverlessapplicationrepository_cloudformation_stack.rotator[0] will be created")
	assert.Contains(t, plan, `module.main.aws_secretsmanager_secret.password_user["legacy_app"] will be created`)
	assert.Contains(t, plan, `module.main.aws_secretsmanager_secret_rotation.password_user["legacy_app"] will be created`)

	assert.Contains(t, plan, "pgaudit")
	assert.Contains(t, plan, "pg_stat_statements")
	assert.Contains(t, plan, `CREATE EXTENSION IF NOT EXISTS \"vector\";`)
}

func TestEnabledFalse(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "complete", "dis", map[string]interface{}{"enabled": false})

	// Nothing is created; only the (empty) outputs change
	assert.NotContains(t, plan, "will be created")
	assert.NotContains(t, plan, "Plan:")
	assert.Regexp(t, `app_user_connect_arns\s+= \{\}`, plan)
}
