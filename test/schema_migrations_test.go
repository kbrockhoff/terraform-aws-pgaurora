package test

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// planResources returns the addresses of the resources a plan JSON creates or changes, sorted
func planResources(t *testing.T, planJSON string) []string {
	t.Helper()
	var plan struct {
		ResourceChanges []struct {
			Address string `json:"address"`
			Mode    string `json:"mode"`
		} `json:"resource_changes"`
	}
	require.NoError(t, json.Unmarshal([]byte(planJSON), &plan))
	var out []string
	for _, rc := range plan.ResourceChanges {
		if rc.Mode == "managed" {
			out = append(out, rc.Address)
		}
	}
	sort.Strings(out)
	return out
}

// readBaseline reads a test/testdata/root-baseline-*.txt file, skipping comment lines
func readBaseline(t *testing.T, name string) []string {
	t.Helper()
	f, err := os.Open(filepath.Join("testdata", name))
	require.NoError(t, err)
	defer func() { _ = f.Close() }()
	var out []string
	s := bufio.NewScanner(f)
	for s.Scan() {
		line := strings.TrimSpace(s.Text())
		// Data sources read during plan are not resources the root creates
		if line == "" || strings.HasPrefix(line, "#") || strings.Contains(line, ".data.") || strings.HasPrefix(line, "data.") {
			continue
		}
		out = append(out, line)
	}
	require.NoError(t, s.Err())
	sort.Strings(out)
	return out
}

// assertNoMigrationSecrets checks the plan for credentials and SQL text: the submodule passes neither
func assertNoMigrationSecrets(t *testing.T, text string, planJSON string) {
	t.Helper()
	assertNoSecrets(t, text, planJSON)
	assert.NotContains(t, planJSON, "PGPASSWORD")
	assert.NotContains(t, planJSON, "FLYWAY_PASSWORD")
	assert.NotContains(t, planJSON, "MIGRATE_TEST")
	// SQL stays in the application repository: nothing in the submodule's resources carries it
	var plan struct {
		ResourceChanges []json.RawMessage `json:"resource_changes"`
	}
	require.NoError(t, json.Unmarshal([]byte(planJSON), &plan))
	for _, rc := range plan.ResourceChanges {
		var head struct {
			Address string `json:"address"`
		}
		require.NoError(t, json.Unmarshal(rc, &head))
		if strings.HasPrefix(head.Address, "module.migrations.") {
			assert.NotRegexp(t, `(?i)CREATE (TABLE|INDEX)`, string(rc), head.Address)
		}
	}
}

// Development defaults: no alarm, validate allowed, gate off, 7-day logs, ARM64 512/1024, bucket encrypted
// with the passed key
func TestSchemaMigrationsDefaults(t *testing.T) {
	t.Parallel()

	text, planJSON := planDir(t, "test/fixtures/schema-migrations-defaults", "smd", nil)
	assertNoMigrationSecrets(t, text, planJSON)

	assert.Contains(t, text, "module.migrations.aws_ecs_cluster.this[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_ecs_task_definition.this[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_ecr_pull_through_cache_rule.ecr_public[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_iam_role.pipeline[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_ssm_parameter.config[0] will be created")
	assert.NotContains(t, text, "aws_cloudwatch_metric_alarm.failed")
	assert.NotContains(t, text, "aws_scheduler_schedule.drift")

	assert.Regexp(t, `retention_in_days\s+= 7`, text)
	assert.Regexp(t, `cpu_architecture\s+= "ARM64"`, text)
	assert.Regexp(t, `cpu\s+= "512"`, text)
	assert.Regexp(t, `memory\s+= "1024"`, text)
	assert.Regexp(t, `kms_master_key_id\s+= "arn:aws:kms:[a-z0-9-]+:[0-9]{12}:key/00000000-0000-0000-0000-000000000000"`, text)
	assert.Contains(t, planJSON, `\"name\":\"ALLOW_VALIDATE\",\"value\":\"true\"`)
	assert.Contains(t, planJSON, `\"name\":\"DESTRUCTIVE_GATE\",\"value\":\"false\"`)
	assert.Contains(t, planJSON, `\"readonlyRootFilesystem\":true`)
	// The pipeline may not open a shell in the runner
	assert.Contains(t, planJSON, "ecs:enable-execute-command")
}

// Production: gate on, validate off, alarm routed to the topic, bucket kept on destroy, extended logs
func TestSchemaMigrationsEnhanced(t *testing.T) {
	t.Parallel()

	text, planJSON := planDir(t, "test/fixtures/schema-migrations-production", "smp", nil)
	assertNoMigrationSecrets(t, text, planJSON)

	assert.Contains(t, text, "module.migrations.aws_cloudwatch_metric_alarm.failed[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_scheduler_schedule.drift[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_iam_role.scheduler[0] will be created")
	assert.Regexp(t, `alarm_actions\s+= \[\s+\+ "arn:aws:sns:[a-z0-9-]+:[0-9]{12}:smp-[a-z0-9]+-alarms"`, text)
	assert.Regexp(t, `force_destroy\s+= false`, text)
	assert.Regexp(t, `retention_in_days\s+= 365`, text)
	assert.Contains(t, planJSON, `\"name\":\"ALLOW_VALIDATE\",\"value\":\"false\"`)
	assert.Contains(t, planJSON, `\"name\":\"DESTRUCTIVE_GATE\",\"value\":\"true\"`)
	assert.Contains(t, planJSON, `\"name\":\"LOCK_TIMEOUT\",\"value\":\"5s\"`)
	for _, s := range []string{"failed", "lock_timeout", "bundle_rejected", "destructive_blocked", "abandoned"} {
		assert.Contains(t, text, `module.migrations.aws_cloudwatch_log_metric_filter.failed["`+s+`"] will be created`)
	}
}

// Pipeline trust: audience, environment subject, the released shared workflow and the repository ID
func TestSchemaMigrationsTrust(t *testing.T) {
	t.Parallel()

	text, planJSON := planDir(t, "test/fixtures/schema-migrations-trust", "smt", nil)
	assertNoMigrationSecrets(t, text, planJSON)

	assert.Contains(t, planJSON, "token.actions.githubusercontent.com:aud")
	assert.Contains(t, planJSON, "token.actions.githubusercontent.com:sub")
	assert.Contains(t, planJSON, "token.actions.githubusercontent.com:job_workflow_ref")
	assert.Contains(t, planJSON, "kbrockhoff/terraform-aws-pgaurora/.github/workflows/schema-migrations.yml@refs/tags/v*")
	assert.Contains(t, planJSON, "token.actions.githubusercontent.com:repository_id")
	assert.Contains(t, planJSON, "repo:example-org/example-app:environment:uat")
}

// No pipeline role: the caller attaches pipeline_policy_json to its own role
func TestSchemaMigrationsRoleOnly(t *testing.T) {
	t.Parallel()

	text, _ := planDir(t, "test/fixtures/schema-migrations-role-only", "smr", nil)

	assert.NotContains(t, text, "aws_iam_role.pipeline")
	assert.Contains(t, text, "module.migrations.aws_iam_role.task[0] will be created")
	assert.Contains(t, text, "pipeline_policy_json")
}

// An existing ECS cluster and cache rule, and HTTPS egress narrowed to a prefix list and a CIDR
func TestSchemaMigrationsExistingCluster(t *testing.T) {
	t.Parallel()

	text, _ := planDir(t, "test/fixtures/schema-migrations-existing-ecs", "sme", nil)

	assert.NotContains(t, text, "aws_ecs_cluster.this")
	assert.NotContains(t, text, "aws_ecr_pull_through_cache_rule")
	assert.NotContains(t, text, "to_aws_apis_any")
	assert.Contains(t, text, `module.migrations.aws_vpc_security_group_egress_rule.to_aws_apis_prefix_list["pl-63a5400a"] will be created`)
	assert.Contains(t, text, `module.migrations.aws_vpc_security_group_egress_rule.to_aws_apis_cidr["10.0.200.0/24"] will be created`)
	assert.Contains(t, text, "/ecr-public/kbrockhoff/pgaurora-migrator@sha256:")
}

// enabled = false creates nothing
func TestSchemaMigrationsDisabled(t *testing.T) {
	t.Parallel()

	text, _ := planDir(t, "test/fixtures/schema-migrations-defaults", "smx", map[string]interface{}{"enabled": false})

	assert.NotContains(t, text, "will be created")
}

// The example: root module with the migration role, plus the submodule wired from its outputs
func TestTerraformSchemaMigrationsExample(t *testing.T) {
	t.Parallel()

	text, planJSON := planDir(t, "examples/schema-migrations", "smex", nil)
	assertNoMigrationSecrets(t, text, planJSON)

	assert.Contains(t, text, "module.main.aws_rds_cluster.main[0] will be created")
	assert.Contains(t, text, "module.main.terraform_data.setup[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_ecs_task_definition.this[0] will be created")
	assert.Contains(t, text, "module.migrations.aws_iam_role.pipeline[0] will be created")
	assert.Contains(t, planJSON, "schema_migrator")
}

// FR-001: the submodule changes nothing in the root module. The root plans of the defaults and complete
// examples have the same resources as before the feature (test/testdata/root-baseline-*.txt);
// module.migrations, which examples/complete adds on purpose, is ignored.
func TestRootUnchanged(t *testing.T) {
	t.Parallel()

	for _, ex := range []string{"defaults", "complete"} {
		t.Run(ex, func(t *testing.T) {
			t.Parallel()
			_, planJSON := planDir(t, filepath.Join("examples", ex), "rootu", nil)
			var got []string
			for _, a := range planResources(t, planJSON) {
				if !strings.HasPrefix(a, "module.migrations.") {
					got = append(got, a)
				}
			}
			assert.Equal(t, readBaseline(t, "root-baseline-"+ex+".txt"), got)
		})
	}
}
