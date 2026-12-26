package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// Standalone password-rotator submodule with a consumer-managed secret rotation
func TestTerraformPasswordRotatorExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "password-rotator", "pwr", nil)

	assert.Contains(t, plan, "module.password_rotator.aws_serverlessapplicationrepository_cloudformation_stack.rotator[0] will be created")
	assert.Contains(t, plan, "SecretsManagerRDSPostgreSQLRotationMultiUser")
	assert.Regexp(t, `semantic_version\s+= "1\.1\.770"`, plan)
	assert.Contains(t, plan, "aws_secretsmanager_secret_rotation.reporting will be created")
	assert.Contains(t, plan, "module.password_rotator.aws_vpc_security_group_egress_rule.database[0] will be created")
}
