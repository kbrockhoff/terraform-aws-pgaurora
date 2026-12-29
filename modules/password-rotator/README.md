# Password rotator submodule

Deploys the AWS-published Secrets Manager rotation function for PostgreSQL with the alternating-users
strategy (`SecretsManagerRDSPostgreSQLRotationMultiUser`) from the AWS Serverless Application Repository,
into the cluster's VPC. No rotation code is vendored in this repository.

The root module calls this submodule automatically when `users_config.app_users` contains an
`auth = "password"` user. Use it directly only for secrets you manage yourself; see
[`examples/password-rotator`](../../examples/password-rotator).

## How rotation works

Each secret holds `engine`, `host`, `port`, `dbname`, `username`, `password` and `masterarn`. On rotation, the
function signs in with the master secret (`masterarn`) and sets a new password on the alternate user
(`<user>` ↔ `<user>_clone`), then switches the secret to it. Both roles must exist, with `<user>_clone` a
member of `<user>`; the root module's setup SQL creates them. New passwords are 32 letters and digits
(`excludePunctuation`), because AWS DMS cannot read a secret whose password holds some punctuation.

## Network

- The function's security group allows egress on the database port **only** to `cluster_security_group_id`,
  and HTTPS to `secretsmanager_egress_cidr_blocks`.
- The function must reach the Secrets Manager API through the VPC's Secrets Manager endpoint or NAT. The
  default egress allows HTTPS to `0.0.0.0/0`, which covers both; list the endpoint's CIDRs to narrow it.
- Admit the function on the cluster security group with an ingress rule from `security_group_id` (the root
  module does this for its own password users).

## Application version

`application_version` pins the application's semantic version. The default is `1.1.770` (published
2026-12-23). AWS publishes new versions about weekly; set `null` to always take the latest, or pick a version from
`aws serverlessrepo list-application-versions --application-id <application ARN>`.

The application creates the function's IAM role itself (with `AmazonRDSReadOnlyAccess`, VPC access and
the Secrets Manager rotation policy). The Serverless Application Repository publishes the application in the commercial partition only; the module
fails a precondition in GovCloud and China.

## Usage

```hcl
module "password_rotator" {
  source = "kbrockhoff/pgaurora/aws//modules/password-rotator"

  name_prefix               = "orders-prd"
  # Network: the VPC tagged NetworkTags = standard and its subnets tagged nonroutable (which need a path
  # to Secrets Manager), unless vpc_id and subnet_ids are given
  cluster_security_group_id = module.db.security_group_id
  master_secret_arn         = module.db.master_secret_arn
  kms_key_arn               = module.db.kms_key_arn
}
```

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
| [aws_cloudwatch_log_group.rotator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_security_group.rotator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_serverlessapplicationrepository_cloudformation_stack.rotator](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/serverlessapplicationrepository_cloudformation_stack) | resource |
| [aws_vpc_security_group_egress_rule.database](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.secretsmanager](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_cluster_security_group_id"></a> [cluster\_security\_group\_id](#input\_cluster\_security\_group\_id) | Security group of the Aurora cluster. The function may reach only this group on the database port. | `string` | n/a | yes |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of the KMS key that encrypts the master secret, the rotated secrets and the function's log group | `string` | n/a | yes |
| <a name="input_master_secret_arn"></a> [master\_secret\_arn](#input\_master\_secret\_arn) | ARN of the cluster's master user secret, used by the alternating-users strategy to manage users | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names. Usually the parent cluster's name\_prefix. | `string` | n/a | yes |
| <a name="input_application_version"></a> [application\_version](#input\_application\_version) | Semantic version of the SecretsManagerRDSPostgreSQLRotationMultiUser application to deploy. Null deploys the latest published version. | `string` | `"1.1.770"` | no |
| <a name="input_db_port"></a> [db\_port](#input\_db\_port) | Port the cluster listens on | `number` | `5432` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | Retention of the rotation function's log group | `number` | `30` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable' | `string` | `"NetworkTags"` | no |
| <a name="input_secretsmanager_egress_cidr_blocks"></a> [secretsmanager\_egress\_cidr\_blocks](#input\_secretsmanager\_egress\_cidr\_blocks) | Where the function reaches the Secrets Manager API on port 443. Null allows 0.0.0.0/0, which covers both a VPC Secrets Manager endpoint and the public endpoint through NAT; list the endpoint's CIDRs to narrow it. | `list(string)` | `null` | no |
| <a name="input_subnet_ids"></a> [subnet\_ids](#input\_subnet\_ids) | Subnet IDs for the rotation function. Empty uses the VPC's subnets tagged <networktags\_name> = "nonroutable". They must reach the AWS APIs the module needs through VPC endpoints or NAT. | `list(string)` | `[]` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags to apply to all resources | `map(string)` | `{}` | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | VPC ID. Empty uses the VPC tagged <networktags\_name> = "standard", or the VPC of subnet\_ids when given. | `string` | `""` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_function_name"></a> [function\_name](#output\_function\_name) | Name of the password rotation function |
| <a name="output_rotation_lambda_arn"></a> [rotation\_lambda\_arn](#output\_rotation\_lambda\_arn) | ARN of the password rotation function, for aws\_secretsmanager\_secret\_rotation |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | Security group of the rotation function. Admit it on the database port in the cluster security group. |
<!-- END_TF_DOCS -->
