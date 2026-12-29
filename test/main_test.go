package test

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/gruntwork-io/terratest/modules/files"
	"github.com/gruntwork-io/terratest/modules/logger"
	"github.com/gruntwork-io/terratest/modules/random"
	"github.com/gruntwork-io/terratest/modules/terraform"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const RandomIDLength = 10

// TestMain sets up and tears down any shared test resources
func TestMain(m *testing.M) {
	// Run the tests
	m.Run()
}

// Helper function to get default terraform options for testing
func getBaseTerraformOptions(terraformDir string) *terraform.Options {
	return &terraform.Options{
		TerraformDir: terraformDir,
		NoColor:      true,
		RetryableTerraformErrors: map[string]string{
			"RequestError: send request failed":                  "Intermittent AWS API error",
			"NoCredentialProviders: no valid providers in chain": "AWS credentials issue",
			"dial tcp: lookup":                                   "DNS resolution issue",
			"timeout while waiting for plugin to start":          "Plugin timeout",
			"connection reset by peer":                           "Network connectivity issue",
			"TooManyRequestsException":                           "AWS throttling",
			"ThrottlingException":                                "AWS throttling",
			"RequestLimitExceeded":                               "AWS throttling",
			"ServiceUnavailableException":                        "AWS service temporarily unavailable",
			"InternalServerError":                                "AWS internal error",
			"InvalidUserID.NotFound":                             "AWS user/role not found",
			"Throttling":                                         "AWS throttling",
			"RequestTimeout":                                     "AWS request timeout",
			"PendingVerification":                                "AWS account verification pending",
			"OptInRequired":                                      "AWS service opt-in required",
			"InsufficientInstanceCapacity":                       "AWS capacity issue",
			"InvalidAvailabilityZone":                            "AWS AZ issue",
			"InvalidSubnetID.NotFound":                           "AWS subnet not found",
			"InvalidVpcID.NotFound":                              "AWS VPC not found",
			"InvalidGroupId.NotFound":                            "AWS security group not found",
			"DryRunOperation":                                    "AWS dry run operation",
			"RequestExpired":                                     "AWS request expired",
			"SignatureDoesNotMatch":                              "AWS signature mismatch",
			"NetworkInterfaceInUse":                              "AWS network interface in use",
			"InvalidNetworkInterfaceID.NotFound":                 "AWS network interface not found",
			"InvalidInstanceID.NotFound":                         "AWS instance not found",
			"IncorrectInstanceState":                             "AWS instance state issue",
			"InvalidSnapshot.NotFound":                           "AWS snapshot not found",
			"InvalidVolume.NotFound":                             "AWS volume not found",
			"VolumeInUse":                                        "AWS volume in use",
			"IncorrectState":                                     "AWS resource state issue",
			"InvalidKeyPair.NotFound":                            "AWS key pair not found",
			"InvalidAMIID.NotFound":                              "AWS AMI not found",
			"InvalidAMIID.Malformed":                             "AWS AMI ID malformed",
			"InvalidLaunchTemplateName.NotFound":                 "AWS launch template not found",
			"InvalidAutoScalingGroupName":                        "AWS ASG name invalid",
			"AlreadyExistsException":                             "AWS resource already exists",
			"ResourceNotFoundException":                          "AWS resource not found",
			"ResourceInUseException":                             "AWS resource in use",
			"InvalidRequestException":                            "AWS invalid request",
			"EntityAlreadyExistsException":                       "AWS IAM entity already exists",
			"NoSuchEntityException":                              "AWS IAM entity not found",
			"DeleteConflictException":                            "AWS delete conflict",
			"LimitExceededException":                             "AWS limit exceeded",
			"PolicyVersionLimitExceededException":                "AWS policy version limit exceeded",
			"UnmodifiableEntityException":                        "AWS entity unmodifiable",
			"ServiceFailureException":                            "AWS service failure",
			"ConcurrentModificationException":                    "AWS concurrent modification",
			"KeyUsageNotPermittedException":                      "AWS KMS key usage not permitted",
			"KMSInvalidStateException":                           "AWS KMS invalid state",
			"NotFoundException":                                  "AWS KMS key not found",
			"UnsupportedOperationException":                      "AWS KMS unsupported operation",
			"DisabledException":                                  "AWS KMS key disabled",
			"InvalidAliasNameException":                          "AWS KMS alias name invalid",
		},
		MaxRetries: 3,
	}
}

// planExample runs init and plan only (no apply, so nothing is created and nothing needs destroying)
// against an example directory with a unique name prefix, and returns the plan output.
// Plans need read-only AWS credentials for the module's data sources (subnets, engine versions, pricing).
func planExample(t *testing.T, exampleDir string, prefix string, vars map[string]interface{}) string {
	text, _ := planDir(t, filepath.Join("examples", exampleDir), prefix, vars)
	return text
}

// planDir plans a configuration at a repository-relative path in a temporary copy of the repository
// and returns the plan as text and as JSON (terraform show -json), from one plan run
func planDir(t *testing.T, relDir string, prefix string, vars map[string]interface{}) (string, string) {
	dir := copyDir(t, relDir)
	options := getBaseTerraformOptions(dir)
	options.PlanFilePath = filepath.Join(dir, "tfplan")
	options.Vars = map[string]interface{}{"name_prefix": generateTestNamePrefix(prefix)}
	for k, v := range vars {
		options.Vars[k] = v
	}
	text := terraform.InitAndPlan(t, options)
	// The JSON repeats the whole plan; keep it out of the test log
	options.Logger = logger.Discard
	return text, terraform.Show(t, options)
}

// assertNoSecrets fails when a plan carries a credential as a value instead of a secret reference
func assertNoSecrets(t *testing.T, text string, planJSON string) {
	t.Helper()
	assert.NotRegexp(t, `(?m)^\s+\+ password\s+= "`, text)
	assert.NotRegexp(t, `"(password|master_password|secret_string)":"[^"]`, planJSON)
	// An environment entry named *PASSWORD with a value (secret references use valueFrom)
	assert.NotRegexp(t, `PASSWORD[^"\\]*\\?",\\?"value\\?":`, planJSON)
}

// copyExample copies the repository (without .terraform, .git and other hidden folders) to a temporary
// folder for one test and returns the example's path in it. Parallel tests that plan the same example
// would otherwise run terraform init in one directory at the same time and corrupt each other's
// provider installs.
func copyExample(t *testing.T, exampleDir string) string {
	return copyDir(t, filepath.Join("examples", exampleDir))
}

// copyDir copies the repository to a temporary folder for one test and returns relDir's path in it
func copyDir(t *testing.T, relDir string) string {
	root, err := files.CopyTerraformFolderToTemp("..", strings.ReplaceAll(t.Name(), "/", "-"))
	require.NoError(t, err)
	// root is <temp>/<repository folder name>; remove the whole temp folder
	t.Cleanup(func() { _ = os.RemoveAll(filepath.Dir(root)) })
	dir := filepath.Join(root, relDir)

	// The copy leaves out *.tfvars, and examples keep their inputs in terraform.auto.tfvars
	tfvars := filepath.Join("..", relDir, "terraform.auto.tfvars")
	if files.FileExists(tfvars) {
		require.NoError(t, files.CopyFile(tfvars, filepath.Join(dir, "terraform.auto.tfvars")))
	}
	return dir
}

// generateTestNamePrefix generates a unique test name prefix with consistent length
func generateTestNamePrefix(prefix string) string {
	randomId := strings.ToLower(random.UniqueId())
	if len(randomId) > RandomIDLength {
		randomId = randomId[:RandomIDLength]
	} else {
		// Pad with zeros if too short
		randomId = randomId + strings.Repeat("0", RandomIDLength-len(randomId))
	}
	return prefix + "-" + randomId
}
