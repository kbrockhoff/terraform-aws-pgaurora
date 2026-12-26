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
}
```

Leave `iam_role_name` empty to only create the policies and attach `policy_arns` elsewhere.

## Policies

| Key | Covers |
|-----|--------|
| `main` | Caller identity, pricing, the module KMS key and alias, log groups, alarms, the alarm topic, password-user secrets and the RDS-managed master secret |
| `database` | Cluster, instances, parameter and subnet groups, event subscriptions, snapshot restore, the Data API and the RDS Proxy submodule |
| `network` | Security groups and rules, the monitoring, proxy and rotator IAM roles, and the password-rotator CloudFormation stack and Lambda function |

## Scope notes

- **Cluster and instances**: the cluster identifier is `name_prefix`. Instances, parameter groups, event
  subscriptions and alarms are `${name_prefix}-*`.
- **Snapshot restore** reads source snapshots of any name in the region, including snapshots shared from
  other accounts (`cluster-snapshot:*` with any account).
- **The RDS Proxy, its target group and its endpoint** have AWS-generated IDs. `CreateDBProxy` is gated on
  the `Name` tag; the other proxy actions are scoped to the account and region.
- **Security groups** are created and changed only when their `Name` tag starts with `${name_prefix}-`.
  Security group rules have generated IDs and no `Name` tag, so rule actions are scoped to the account and
  region.
- **IAM roles** use exact names (`${name_prefix}-rds-monitoring`, `${name_prefix}-proxy`). The rotator
  stack's role is named by CloudFormation from the stack name, so it is matched as
  `serverlessrepo-${name_prefix}-*`, because CloudFormation truncates generated names to 64 characters. That pattern can never match the cicdrole role.
- **Rotator stack**: CloudFormation deploys the Serverless Application Repository application with the
  pipeline's permissions, so the pipeline needs the Lambda, IAM and `s3:GetObject` (on the repository's
  `awsserverlessrepo-changesets*` staging buckets) actions the application template uses.
- **The Data API** (`rds-data:ExecuteStatement`) is allowed on this cluster only. It runs the initial SQL
  setup with the master secret, which the pipeline can read (`secretsmanager:GetSecretValue` on
  `rds!cluster-*`).

These policies were generated from the provider 6.75.0 lifecycle actions, but have not yet been tested
with a live apply and destroy. Run one in a sandbox, as the deployer role, before relying on them.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50, < 7.0 |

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
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources. | `bool` | `true` | no |
| <a name="input_iam_role_name"></a> [iam\_role\_name](#input\_iam\_role\_name) | Name of an existing IAM role to attach the policies to, typically the role\_name output of terraform-aws-cicdrole. Leave empty to only create the policies. | `string` | `""` | no |
| <a name="input_partition"></a> [partition](#input\_partition) | AWS partition | `string` | `"aws"` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_policy_arns"></a> [policy\_arns](#output\_policy\_arns) | Map of deployer IAM policy ARNs keyed by policy purpose |
| <a name="output_policy_names"></a> [policy\_names](#output\_policy\_names) | Map of deployer IAM policy names keyed by policy purpose |
<!-- END_TF_DOCS -->
