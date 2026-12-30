# Deployer IAM Terraform Module

Creates the least privilege IAM managed policies a CI/CD pipeline needs to provision and
deprovision the parent module's resources. The policies are designed to be attached to the
role created by [terraform-aws-cicdrole](https://github.com/kbrockhoff/terraform-aws-cicdrole),
which already grants Terraform S3 backend access and the OIDC trust, so neither is included here.

Apply this module from a privileged platform configuration, not from the pipeline itself.

## Usage

```hcl
module "cicd_role" {
  source = "github.com/kbrockhoff/terraform-aws-cicdrole"

  name_prefix   = "prod-usw2"
  cicd_provider = "github-actions"
  git_repos     = ["my-infra-repo"]
  # ...
}

module "deployer" {
  source = "github.com/kbrockhoff/terraform-aws-pgaurora//modules/deployer"

  name_prefix   = "prod-usw2" # same prefix the pipeline uses for the parent module
  iam_role_name = module.cicd_role.role_name
  partition     = data.aws_partition.current.partition
  region        = data.aws_region.current.region
  account_id    = data.aws_caller_identity.current.account_id
  vpc_id        = "vpc-0123456789abcdef0" # VPC the cluster is deployed into
}
```

Leave `iam_role_name` empty to only create the policies and attach `policy_arns` elsewhere.

## Policies

| Key | Covers |
|-----|--------|
| `main` | Caller identity, pricing, the module KMS key and alias, log groups, alarms, the alarm topic, password-user secrets and this cluster's RDS-managed master secret |
| `database` | Cluster, instances, parameter and subnet groups, event subscriptions, snapshot restore, the Data API and the RDS Proxy submodule |
| `network` | Security groups and rules, the monitoring, proxy and rotator IAM roles, and the password-rotator CloudFormation stack and Lambda function |
| `cdc-common` | With `cdc_modes` set: Kinesis streams and channels (through Cloud Control for `awscc`), the Glue schema registry, S3 Tables namespaces, dead-letter buckets, VPC endpoints and `/aws/cdc/<name_prefix>/*` log groups |
| `cdc-dms` | With `cdc_modes` containing `dms`: the DMS instance, task, endpoints, certificate, subnet group, event subscriptions and their roles |
| `cdc-debezium` | With `cdc_modes` containing `debezium`: the ECS cluster, service and task definitions, the ECR pull-through cache rule and creation template, the redeploy schedule, the task-failure rule and their roles |
| `schema-migrations` | With `schema_migrations_enabled`: the [schema-migrations](../schema-migrations) submodule's ECS cluster and task definitions, ECR pull-through cache rule and creation template, artifact bucket, run configuration parameter, log groups and metric filters, the drift schedule and its roles |

Pass `cdc_modes = [var.cdc_config.mode]` and `cdc_table_writer_role_arns = [var.cdc_config.table_writer_role_arn]`
for the `dms` and `debezium` modes, and nothing for `none` or `external`, which need no permissions beyond the four base policies. With a pipeline the role holds 6
managed policies from this module (7 with both pipelines).

## Scope notes

- **Cluster and instances**: the cluster identifier is `name_prefix`. Instances, parameter groups, event
  subscriptions and alarms are `${name_prefix}-*`.
- **Snapshot restore** reads source snapshots of any name in the region, including snapshots shared from
  other accounts (`cluster-snapshot:*` with any account).
- **The RDS Proxy and its endpoint** have AWS-generated IDs, so they are scoped by their `Name` tags
  (`${name_prefix}-proxy`, `${name_prefix}-proxy-ro`): as a request tag on create, as a resource tag
  afterwards. The untagged default target group is scoped to the account and region; its actions also
  require the tag-scoped proxy.
- **Security groups** are created and changed only when their `Name` tag starts with `${name_prefix}-`.
  Security group rules have generated IDs and no `Name` tag, so rule actions are scoped to the account and
  region.
- **IAM roles** use exact names (`${name_prefix}-rds-monitoring`, `${name_prefix}-proxy`). CloudFormation
  names the rotator stack's role and truncates it unpredictably
  (`serverlessrepo-sandbox-de-SecretsManagerRDSPostgreS-<suffix>` for a 24 character prefix), so the
  rotator role actions apply to `serverlessrepo-*` roles only with the `pgaurora:rotator =
  ${name_prefix}-pwrotator` tag, which the password-rotator submodule puts on the stack and CloudFormation
  copies to the role. `iam:PassRole` does not evaluate resource tags, so passing a `serverlessrepo-*` role
  is limited to Lambda and the rotator function.
- **The pipeline can change the policies of the roles it manages** (`iam:PutRolePolicy`,
  `iam:UpdateAssumeRolePolicy`). No permissions boundary is enforced yet.
- **Rotator network interfaces**: the provider deletes the rotation function's lingering Lambda network
  interfaces when it deletes the rotator security group. Delete and detach are limited to `vpc_id`; with
  `vpc_id` empty they are not granted, and CloudFormation's own cleanup of the function's interfaces
  must finish before the security group is deleted (it did in the live test).
- **Rotator stack**: CloudFormation deploys the Serverless Application Repository application with the
  pipeline's permissions, so the pipeline needs the Lambda, IAM and `s3:GetObject` (on the repository's
  `awsserverlessrepo-changesets*` staging buckets) actions the application template uses.
- **The Data API** (`rds-data:ExecuteStatement`) is allowed on this cluster only. It runs the initial SQL
  setup with the master secret. The pipeline can create `rds!cluster-*` secrets (RDS does this with the
  caller's permissions), but can read or change only the one whose `aws:rds:primaryDBClusterArn` tag is
  this cluster.

- **CDC resources with generated IDs**: Kinesis channels, DMS instances, tasks, endpoints and
  certificates are scoped to the account and region. Streams, schema registries, subnet groups, event
  subscriptions, ECS, schedules, rules and dead-letter buckets use `<name_prefix>-cdc-<mode>` names, and VPC
  endpoints their `Name` tags.
- **S3 Tables**: namespace and table actions apply to `cdc_table_bucket_arns`, or to any table bucket in
  the account and region when it is empty.
- **Table writer roles**: created outside the module. The pipeline can pass `cdc_table_writer_role_arns`
  to Data Firehose and Kinesis and put, read and delete inline policies on them, but cannot create,
  delete or retrust them. It has no Lake Formation permissions: Lake Formation is managed elsewhere.
- **DMS service roles**: `dms-vpc-role` and `dms-cloudwatch-logs-role` are account-wide names DMS requires.
  The pipeline can create them and attach only the two AWS-managed DMS policies to them.
- **Schema migrations**: resources are named `<name_prefix>-*-migrate*` (any `instance_name`); the parameter
  is under `/<name_prefix>/schema-migrations/` and the log group under
  `/aws/rds/cluster/*/schema-migrations/*`. The pipeline can pass roles only to ECS tasks, EventBridge
  Scheduler and ECR, and can create the ECS service-linked role.
- **The CDC and schema-migrations policies have not been verified with a live apply** as the deployer role yet; the base policies
  below have.

These policies were verified with a live apply and destroy as the deployer role, covering the root module
(password user, rotator, Data API setup) and the proxy submodule with a reader endpoint.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [aws_iam_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_policy) | resource |
| [aws_iam_role_policy_attachment.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_account_id"></a> [account\_id](#input\_account\_id) | AWS account ID where the parent module is deployed | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names. Must match the name\_prefix used when deploying the parent module. e.g. 'prod-usw2'. | `string` | n/a | yes |
| <a name="input_region"></a> [region](#input\_region) | AWS region where the parent module is deployed | `string` | n/a | yes |
| <a name="input_cdc_modes"></a> [cdc\_modes](#input\_cdc\_modes) | Change data capture pipelines the parent module deploys (cdc\_config.mode): any of dms and debezium. Each adds its policy, plus a shared cdc-common policy. Empty for modes none and external, which need no extra permissions. | `list(string)` | `[]` | no |
| <a name="input_cdc_table_bucket_arns"></a> [cdc\_table\_bucket\_arns](#input\_cdc\_table\_bucket\_arns) | S3 table buckets the CDC pipelines write to (cdc\_config.table\_bucket\_arn). Empty allows any table bucket in the account and region. | `list(string)` | `[]` | no |
| <a name="input_cdc_table_writer_role_arns"></a> [cdc\_table\_writer\_role\_arns](#input\_cdc\_table\_writer\_role\_arns) | Externally managed IAM roles that write the CDC raw tables (cdc\_config.table\_writer\_role\_arn). The deployer may pass them to Data Firehose (dms) or Kinesis (debezium) and manage the module's inline delivery policy on them, but not create, delete or change their trust. Required when cdc\_modes is not empty. Lake Formation is managed outside the module, so the deployer gets no Lake Formation permissions. | `list(string)` | `[]` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources. | `bool` | `true` | no |
| <a name="input_iam_role_name"></a> [iam\_role\_name](#input\_iam\_role\_name) | Name of an existing IAM role to attach the policies to, typically the role\_name output of terraform-aws-cicdrole. Leave empty to only create the policies. | `string` | `""` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key; the VPC is found by the value 'standard' when vpc\_id is empty | `string` | `"NetworkTags"` | no |
| <a name="input_partition"></a> [partition](#input\_partition) | AWS partition | `string` | `"aws"` | no |
| <a name="input_schema_migrations_enabled"></a> [schema\_migrations\_enabled](#input\_schema\_migrations\_enabled) | Add the policy for modules/schema-migrations instances (named <name\_prefix>-<instance>-migrate): ECS cluster and task definition, artifact bucket, roles, ECR pull-through cache, run configuration parameter, metric filters and the drift schedule. The security group, log group and alarm are covered by the network and main policies. | `bool` | `false` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources. | `map(string)` | `{}` | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | ID of the VPC the parent module deploys the cluster into. Allows deleting the password rotator's lingering Lambda network interfaces in that VPC only. Empty uses the VPC tagged <networktags\_name> = "standard"; with no such VPC, no network interface deletion is granted. | `string` | `""` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_policy_arns"></a> [policy\_arns](#output\_policy\_arns) | Map of deployer IAM policy ARNs keyed by policy purpose |
| <a name="output_policy_names"></a> [policy\_names](#output\_policy\_names) | Map of deployer IAM policy names keyed by policy purpose |
<!-- END_TF_DOCS -->
