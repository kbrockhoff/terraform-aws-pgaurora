package test

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

// Self-contained restore: a source cluster, a manual snapshot of it, and a cluster restored from the snapshot
func TestTerraformSnapshotRestoreExample(t *testing.T) {
	t.Parallel()

	plan := planExample(t, "snapshot-restore", "snr", nil)

	assert.Contains(t, plan, "module.source.aws_rds_cluster.main[0] will be created")
	assert.Contains(t, plan, "aws_db_cluster_snapshot.source[0] will be created")
	assert.Contains(t, plan, "module.main.aws_rds_cluster.main[0] will be created")
	assert.Regexp(t, `snapshot_identifier\s+= \(known after apply\)`, plan)
	assert.Contains(t, plan, "module.main.terraform_data.setup[0] will be created")
	assert.NotContains(t, plan, "module.source.terraform_data.setup")
}
