package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// UAT cluster with one reader behind an IAM-only RDS Proxy
func TestTerraformProxyExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "proxy", "prx", nil)

	assert.Contains(t, plan, "module.proxy.aws_db_proxy.main[0] will be created")
	assert.Regexp(t, `require_tls\s+= true`, plan)
	assert.Regexp(t, `default_auth_scheme\s+= "IAM_AUTH"`, plan)
	assert.Contains(t, plan, "module.proxy.aws_db_proxy_endpoint.reader[0] will be created")
	assert.Regexp(t, `target_role\s+= "READ_ONLY"`, plan)
	assert.Contains(t, plan, "module.proxy.aws_vpc_security_group_ingress_rule.cluster_from_proxy[0] will be created")
	assert.NotContains(t, plan, "aws_secretsmanager_secret.password_user")
}
