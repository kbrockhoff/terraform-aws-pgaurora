package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// mode = none (the default): an upgrade from v0.1.0 adds nothing CDC-related (FR-001)
func TestTerraformCdcNone(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "defaults", "cdcn", nil)

	assert.NotContains(t, plan, "rds.logical_replication")
	assert.NotContains(t, plan, "max_slot_wal_keep_size")
	assert.NotContains(t, plan, "cdc_replicator")
	assert.NotContains(t, plan, "module.main.module.cdc_")
	assert.NotContains(t, plan, "aws_vpc_security_group_ingress_rule.cdc_")
}
