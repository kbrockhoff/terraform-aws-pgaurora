# RDS Proxy submodule

Creates an Amazon RDS Proxy in front of an Aurora PostgreSQL cluster built by the root module.

- **Authentication**: IAM only, end to end (`default_auth_scheme = "IAM_AUTH"`). Clients connect with an IAM
  auth token generated for the proxy endpoint, and the proxy connects to the database with its own role,
  which is allowed only `rds-db:connect` for `iam_user_names`. The proxy holds no secrets.
- **Password users are not supported** through the proxy. They connect directly to the cluster endpoints.
- **TLS is required** (`require_tls = true`).
- **Endpoints**: a read-write endpoint, plus a read-only endpoint routed to readers when
  `reader_endpoint_enabled = true`. Enable it only when the cluster has readers.
- **Network**: its own security group (ingress on the database port from `allowed_security_group_ids` and
  `allowed_cidr_blocks`, egress only to the cluster security group), and an ingress rule on the cluster
  security group admitting the proxy.
- **Logs**: `/aws/rds/proxy/<name_prefix>-proxy`, encrypted with `kms_key_arn`. The root module's key policy
  already allows this log group.

## Usage

```hcl
module "proxy" {
  source = "kbrockhoff/pgaurora/aws//modules/proxy"

  name_prefix               = module.db_context.name_prefix
  cluster_id                = module.db.cluster_id
  cluster_resource_id       = module.db.cluster_resource_id
  cluster_security_group_id = module.db.security_group_id
  # Network: the VPC tagged NetworkTags = standard and its subnets tagged database, unless
  # vpc_id and subnet_ids are given
  kms_key_arn               = module.db.kms_key_arn
  iam_user_names            = keys(module.db.app_user_connect_arns)
  reader_endpoint_enabled   = true
  allowed_security_group_ids = [aws_security_group.app.id]
}
```

Grant application roles `rds-db:connect` on the ARNs from this module's `client_connect_arns`
(`dbuser:prx-<id>/<user>`). The root module's `app_user_connect_arns` authorize direct cluster connections only.
Generate the token for the proxy host:

```sh
aws rds generate-db-auth-token --hostname <proxy_endpoint> --port 5432 --username orders_api
```

Pool defaults: idle client timeout 1800 s, borrow timeout 120 s, max connections 80 % and max idle 40 %.
Override them with `pool_config`. Session pinning filters are not supported for PostgreSQL.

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
| [aws_cloudwatch_log_group.proxy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_db_proxy.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_proxy) | resource |
| [aws_db_proxy_default_target_group.main](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_proxy_default_target_group) | resource |
| [aws_db_proxy_endpoint.reader](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_proxy_endpoint) | resource |
| [aws_db_proxy_target.cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/db_proxy_target) | resource |
| [aws_iam_role.proxy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.connect](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_security_group.proxy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_vpc_security_group_egress_rule.to_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.cluster_from_proxy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_cidr_blocks](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.from_security_groups](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_cluster_id"></a> [cluster\_id](#input\_cluster\_id) | Identifier of the Aurora PostgreSQL cluster to front | `string` | n/a | yes |
| <a name="input_cluster_resource_id"></a> [cluster\_resource\_id](#input\_cluster\_resource\_id) | Resource ID of the cluster (cluster-XXXX), used to scope rds-db:connect | `string` | n/a | yes |
| <a name="input_cluster_security_group_id"></a> [cluster\_security\_group\_id](#input\_cluster\_security\_group\_id) | Security group of the cluster. The module adds an ingress rule to it for the proxy. | `string` | n/a | yes |
| <a name="input_iam_user_names"></a> [iam\_user\_names](#input\_iam\_user\_names) | Database users allowed through the proxy. All authenticate with IAM; password users connect directly to the cluster. | `list(string)` | n/a | yes |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of the KMS key that encrypts the proxy log group | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names. Usually the parent cluster's name\_prefix. | `string` | n/a | yes |
| <a name="input_allowed_cidr_blocks"></a> [allowed\_cidr\_blocks](#input\_allowed\_cidr\_blocks) | IPv4 CIDR blocks admitted to the proxy on the database port | `list(string)` | `[]` | no |
| <a name="input_allowed_security_group_ids"></a> [allowed\_security\_group\_ids](#input\_allowed\_security\_group\_ids) | Security groups admitted to the proxy on the database port | `list(string)` | `[]` | no |
| <a name="input_db_port"></a> [db\_port](#input\_db\_port) | Port the cluster and proxy listen on | `number` | `5432` | no |
| <a name="input_debug_logging"></a> [debug\_logging](#input\_debug\_logging) | Log the SQL statements passing through the proxy. Leave off outside troubleshooting: statements can contain sensitive data. | `bool` | `false` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | Retention of the proxy log group | `number` | `30` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key: the VPC is found by the value 'standard', subnets by 'database' | `string` | `"NetworkTags"` | no |
| <a name="input_pool_config"></a> [pool\_config](#input\_pool\_config) | Connection pool settings for the proxy's default target group, plus the client idle timeout | <pre>object({<br/>    idle_client_timeout          = optional(number, 1800)<br/>    connection_borrow_timeout    = optional(number, 120)<br/>    max_connections_percent      = optional(number, 80)<br/>    max_idle_connections_percent = optional(number, 40)<br/>    session_pinning_filters      = optional(list(string), [])<br/>    init_query                   = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_reader_endpoint_enabled"></a> [reader\_endpoint\_enabled](#input\_reader\_endpoint\_enabled) | Create a read-only proxy endpoint that routes to the cluster's readers. Enable only when the cluster has readers. | `bool` | `false` | no |
| <a name="input_subnet_ids"></a> [subnet\_ids](#input\_subnet\_ids) | Subnet IDs for the proxy. Empty uses the VPC's subnets tagged <networktags\_name> = "database". They must reach the AWS APIs the module needs through VPC endpoints or NAT. | `list(string)` | `[]` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags to apply to all resources | `map(string)` | `{}` | no |
| <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id) | VPC ID. Empty uses the VPC tagged <networktags\_name> = "standard", or the VPC of subnet\_ids when given. | `string` | `""` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_client_connect_arns"></a> [client\_connect\_arns](#output\_client\_connect\_arns) | Map of user name to the rds-db:connect ARN clients need to connect through the proxy (dbuser:prx-<id>/<user>). Cluster-scoped ARNs do not authorize proxy connections. |
| <a name="output_proxy_arn"></a> [proxy\_arn](#output\_proxy\_arn) | ARN of the RDS Proxy |
| <a name="output_proxy_endpoint"></a> [proxy\_endpoint](#output\_proxy\_endpoint) | Read-write proxy endpoint. Connect with an IAM auth token generated for this host and TLS. |
| <a name="output_proxy_reader_endpoint"></a> [proxy\_reader\_endpoint](#output\_proxy\_reader\_endpoint) | Read-only proxy endpoint. Empty unless reader\_endpoint\_enabled. |
| <a name="output_role_arn"></a> [role\_arn](#output\_role\_arn) | ARN of the IAM role the proxy uses to connect to the database |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | Security group of the proxy. Add ingress rules to it for additional consumers. |
<!-- END_TF_DOCS -->
