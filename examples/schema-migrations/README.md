# Schema Migrations Example

A Development cluster with GitOps schema migrations (`modules/schema-migrations`):

- The cluster declares the migration role: `schema_migrator` is an IAM read-write app user whose schemas
  are the history schema (`schema_migrations`) and the application schema (`app`). The cluster's setup
  creates both schemas and lets the migrator create objects in them.
- The submodule adds the migration runner (an on-demand ECS Fargate task in the cluster's subnets), its
  artifact bucket, a GitHub Actions OIDC pipeline role and the run configuration parameter.
- [`caller-workflow.yml`](caller-workflow.yml) is the workflow to copy into the application repository. It
  calls this repository's shared workflow: `plan-validate` on pull requests, then `plan-apply` through
  development, UAT and production.
- [`migrations/`](migrations/) holds sample migrations: a table, a concurrent index with
  `executeInTransaction=false`, a repeatable view and a column drop with an allow-destructive marker.

Set `oidc_provider_arn` to your account's `token.actions.githubusercontent.com` provider, and replace the
`repo:example-org/example-app:…` subjects with your repository's.

```bash
terraform init
terraform plan
```

The pipeline trusts only released tags of the shared workflow, so pin `uses:` in the caller workflow to the
same release as the module `source`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |

## Providers

No providers.

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_main"></a> [main](#module\_main) | ../../ | n/a |
| <a name="module_migrations"></a> [migrations](#module\_migrations) | ../../modules/schema-migrations | n/a |

## Resources

No resources.

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names. Recommend including environment and region. e.g. 'prod-usw2'. | `string` | n/a | yes |
| <a name="input_oidc_provider_arn"></a> [oidc\_provider\_arn](#input\_oidc\_provider\_arn) | ARN of the account's GitHub Actions OIDC provider (token.actions.githubusercontent.com) | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_cluster_id"></a> [cluster\_id](#output\_cluster\_id) | Identifier of the Aurora PostgreSQL cluster |
| <a name="output_config_parameter_name"></a> [config\_parameter\_name](#output\_config\_parameter\_name) | Parameter for the shared workflow's config-parameter input (GitHub environment variable MIGRATIONS\_CONFIG\_PARAMETER) |
| <a name="output_log_group_name"></a> [log\_group\_name](#output\_log\_group\_name) | Run log group |
| <a name="output_monthly_cost_estimate"></a> [monthly\_cost\_estimate](#output\_monthly\_cost\_estimate) | Estimated monthly cost in USD of the migration runner |
| <a name="output_pipeline_role_arn"></a> [pipeline\_role\_arn](#output\_pipeline\_role\_arn) | Role for the shared workflow's role-arn input (GitHub environment variable MIGRATIONS\_ROLE\_ARN) |
<!-- END_TF_DOCS -->
