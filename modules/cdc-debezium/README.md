# CDC Debezium submodule

Streams changes from an Aurora PostgreSQL cluster to an Iceberg table in an S3 table bucket with Debezium
Server. The root module calls it when `cdc_config.mode = "debezium"`.

It creates:

- one Debezium Server task on ECS Fargate (ARM64, 0.5 vCPU / 1 GB for Development, 1 vCPU / 2 GB for
  Production), running the unmodified `quay.io/debezium/server` image pinned by tag and digest
  (`3.8.0.Final`). The image is pulled through an ECR pull-through cache rule for quay.io, so tasks need
  no internet access.
- configuration entirely through environment variables: the PostgreSQL connector with `pgoutput`, the
  publication the root module created, slot `<name_prefix with _>_debezium`, offsets in the
  `debezium_cdc.debezium_offsets` table on the cluster itself, and the Kinesis sink. Credentials come from the
  replication secret as ECS secrets, never as plain variables.
- the shared delivery path ([`cdc-kinesis-delivery`](../cdc-kinesis-delivery)); the channel runs as
  `table_writer_role_arn`, created outside the module with any Lake Formation grants, and the module
  attaches only its delivery policy to it
- no VPC endpoints: the tasks reach Secrets Manager, Kinesis, CloudWatch Logs, ECR and S3 (image layers)
  through the VPC's own endpoints or NAT, so place them in subnets that have one of them. By default the
  tasks run in the VPC tagged `NetworkTags = standard`, in its subnets tagged `nonroutable`;
  `network.vpc_id` and `network.subnet_ids` override them
- an EventBridge Scheduler schedule (`redeploy_schedule`, weekly by default) that forces a new deployment,
  so the task picks up the rotated credential well within the rotation period
- a running-task alarm (Container Insights tiers) and an EventBridge rule that reports tasks stopping with
  a non-zero exit to the alarm topic

The service never runs two tasks at once (`maximum_percent = 100`, `minimum_healthy_percent = 0`): two
connectors on one slot would fail. A deployment stops the old task before starting the new one, so expect a
minute or two of extra latency, not data loss: offsets resume from the last flushed position.

## Runbooks

- **Task keeps stopping**: read `/aws/cdc/<name_prefix>/debezium` (JSON logs). Authentication errors right
  after a rotation clear on the next deployment: `aws ecs update-service --force-new-deployment`.
- **Slot lag alarm**: the task is stopped or slow. If the slot was invalidated by the WAL cap, delete the
  offsets row (`DELETE FROM debezium_cdc.debezium_offsets`) and redeploy with `initial_snapshot = true` to
  re-snapshot, then continue streaming.
- **Records in the dead-letter bucket** and **channel recreation**: as for [`cdc-dms`](../cdc-dms#runbooks).
- **Upgrading Debezium**: set `cdc_config.debezium.image_tag` and `image_digest` together (the index digest
  of the multi-arch image), apply, and watch the deployment's circuit breaker.
- **Extra connector properties**: `engine.extra_properties` adds Debezium properties as environment
  variables. Properties the module manages (connection, slot, publication, offsets, sink) are rejected.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.11 |
| <a name="requirement_archive"></a> [archive](#requirement\_archive) | >= 2.4 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.50 |
| <a name="requirement_awscc"></a> [awscc](#requirement\_awscc) | >= 1.112 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | 6.75.0 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_delivery"></a> [delivery](#module\_delivery) | ../cdc-kinesis-delivery | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_event_rule.task_failed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_rule) | resource |
| [aws_cloudwatch_event_target.task_failed](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_target) | resource |
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_metric_alarm.running_tasks](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_ecr_pull_through_cache_rule.quay](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecr_pull_through_cache_rule) | resource |
| [aws_ecr_repository_creation_template.quay](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecr_repository_creation_template) | resource |
| [aws_ecs_cluster.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_cluster) | resource |
| [aws_ecs_service.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_service) | resource |
| [aws_ecs_task_definition.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_task_definition) | resource |
| [aws_iam_role.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.repository_creation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.scheduler](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.execution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.repository_creation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.scheduler](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.task](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_scheduler_schedule.redeploy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/scheduler_schedule) | resource |
| [aws_security_group.pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_vpc_security_group_egress_rule.to_aws_apis](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.to_cluster](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.cluster_from_pipeline](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [terraform_data.slot_cleanup](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.source_ready](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_kms_key_arn"></a> [kms\_key\_arn](#input\_kms\_key\_arn) | ARN of the customer managed KMS key for the stream, the DLQ, the logs, the table and cached images | `string` | n/a | yes |
| <a name="input_name_prefix"></a> [name\_prefix](#input\_name\_prefix) | Organization unique prefix to use for resource names, usually the parent cluster's name\_prefix | `string` | n/a | yes |
| <a name="input_source_database"></a> [source\_database](#input\_source\_database) | The Aurora PostgreSQL cluster to capture from.<br/>- cluster\_arn, master\_secret\_arn: used through the RDS Data API to drop the replication slot and<br/>  offsets table on destroy. The cluster must have the Data API enabled.<br/>- writer\_endpoint, port, database\_name: where Debezium connects. Use the cluster (writer) endpoint.<br/>- cluster\_security\_group\_id: the cluster's security group.<br/>- secret\_arn: Secrets Manager secret with username and password keys for a user that has the<br/>  rds\_replication role, SELECT on the captured tables, and owns offsets\_schema.<br/>- publication\_name: existing publication covering the captured tables.<br/>- offsets\_schema: existing schema where Debezium keeps its offsets table. It is excluded from capture. | <pre>object({<br/>    cluster_arn               = string<br/>    master_secret_arn         = string<br/>    writer_endpoint           = string<br/>    port                      = optional(number, 5432)<br/>    database_name             = string<br/>    cluster_security_group_id = string<br/>    secret_arn                = string<br/>    publication_name          = string<br/>    offsets_schema            = optional(string, "debezium_cdc")<br/>  })</pre> | n/a | yes |
| <a name="input_table_bucket_arn"></a> [table\_bucket\_arn](#input\_table\_bucket\_arn) | ARN of the S3 table bucket the raw table is written to | `string` | n/a | yes |
| <a name="input_table_writer_role_arn"></a> [table\_writer\_role\_arn](#input\_table\_writer\_role\_arn) | ARN of the externally managed IAM role the Kinesis channel uses to write the raw table. Its trust policy<br/>must allow kinesis.amazonaws.com; Lake Formation grants on the table, when Lake Formation governs the<br/>account's S3 Tables integration, are managed outside this module. The module attaches the delivery<br/>policy (stream read, table write, schema read, dead-letter bucket, logs, KMS) to it. | `string` | n/a | yes |
| <a name="input_alarms"></a> [alarms](#input\_alarms) | Pipeline alarms. enabled = null takes the environment default (on for Production and MissionCritical). | <pre>object({<br/>    enabled       = optional(bool)<br/>    sns_topic_arn = optional(string, "")<br/>  })</pre> | `{}` | no |
| <a name="input_cluster_ingress"></a> [cluster\_ingress](#input\_cluster\_ingress) | Add the PostgreSQL ingress rule from the pipeline to the cluster security group. The root module adds its own rule, so it sets this to false; set true when using this module standalone. | `bool` | `false` | no |
| <a name="input_data_tags"></a> [data\_tags](#input\_data\_tags) | Additional tags for resources that hold change data | `map(string)` | `{}` | no |
| <a name="input_delivery"></a> [delivery](#input\_delivery) | Raw table and stream settings. Null values take the environment defaults. | <pre>object({<br/>    namespace                 = optional(string)<br/>    table_name                = optional(string, "cdc_raw_debezium")<br/>    data_freshness_seconds    = optional(number, 300)<br/>    stream_retention_hours    = optional(number)<br/>    subscriber_principal_arns = optional(list(string), [])<br/>    remove_table_on_destroy   = optional(bool, false)<br/>  })</pre> | `{}` | no |
| <a name="input_enabled"></a> [enabled](#input\_enabled) | Set to false to prevent the module from creating any resources | `bool` | `true` | no |
| <a name="input_engine"></a> [engine](#input\_engine) | Debezium Server settings. Null values take the module-pinned image and the environment defaults.<br/>- image\_tag, image\_digest: quay.io/debezium/server version. Change both together.<br/>- cpu, memory: Fargate task size.<br/>- cpu\_architecture: ARM64 or X86\_64.<br/>- initial\_snapshot: emit the existing rows (snapshot.mode initial) or start from now (no\_data).<br/>- heartbeat\_interval\_ms: heartbeat that keeps the slot advancing on an idle database.<br/>- extra\_properties: additional debezium.source.* properties, keyed without the prefix<br/>  (for example "max.batch.size" = "4096"). Keys that the module manages are rejected. | <pre>object({<br/>    image_tag             = optional(string)<br/>    image_digest          = optional(string)<br/>    cpu                   = optional(number)<br/>    memory                = optional(number)<br/>    cpu_architecture      = optional(string, "ARM64")<br/>    initial_snapshot      = optional(bool, true)<br/>    heartbeat_interval_ms = optional(number, 60000)<br/>    extra_properties      = optional(map(string), {})<br/>  })</pre> | `{}` | no |
| <a name="input_environment_type"></a> [environment\_type](#input\_environment\_type) | Environment type for configuration defaults: None, Ephemeral, Development, Testing, UAT, Production, MissionCritical | `string` | `"Development"` | no |
| <a name="input_image"></a> [image](#input\_image) | Image supply. create\_pull\_through\_cache\_rule adds an ECR pull-through cache rule for quay.io under repository\_prefix (default <name\_prefix>-quay). Set it false to use an existing rule, and give its prefix. | <pre>object({<br/>    create_pull_through_cache_rule = optional(bool, true)<br/>    repository_prefix              = optional(string)<br/>  })</pre> | `{}` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | Retention of the pipeline's CloudWatch log groups | `number` | `30` | no |
| <a name="input_network"></a> [network](#input\_network) | VPC and private subnets the Debezium task runs in (2 or more Availability Zones for UAT and above).<br/>Defaults: the VPC tagged <networktags\_name> = "standard" and its subnets tagged "nonroutable";<br/>vpc\_id and subnet\_ids override them (explicit subnets also set the VPC).<br/>The module creates no VPC endpoints: the subnets must reach Secrets Manager, Kinesis, CloudWatch Logs,<br/>ECR and S3 (image layers) through the VPC's own endpoints or NAT. | <pre>object({<br/>    vpc_id     = optional(string, "")<br/>    subnet_ids = optional(list(string), [])<br/>  })</pre> | `{}` | no |
| <a name="input_networktags_name"></a> [networktags\_name](#input\_networktags\_name) | Name of the network tags key: the VPC is found by the value 'standard', subnets by 'nonroutable' | `string` | `"NetworkTags"` | no |
| <a name="input_redeploy_schedule"></a> [redeploy\_schedule](#input\_redeploy\_schedule) | EventBridge Scheduler expression for the forced redeploy that picks up the rotated credential | `string` | `"rate(7 days)"` | no |
| <a name="input_source_ready"></a> [source\_ready](#input\_source\_ready) | Opaque value the root module sets from the setup SQL and the replication secret's rotation. The producer starts only after it is known, so the database objects and a valid credential exist first. | `string` | `""` | no |
| <a name="input_tables"></a> [tables](#input\_tables) | Tables to capture, matching the root module's publication, so the initial snapshot reads only these: whole schemas, schema.table entries, or all = true for every table in the database | <pre>object({<br/>    schemas = optional(list(string), ["public"])<br/>    tables  = optional(list(string), [])<br/>    all     = optional(bool, false)<br/>  })</pre> | `{}` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags/labels to apply to all resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_channel_arn"></a> [channel\_arn](#output\_channel\_arn) | ARN of the Kinesis channel writing the raw table |
| <a name="output_dlq_bucket_name"></a> [dlq\_bucket\_name](#output\_dlq\_bucket\_name) | Name of the dead-letter bucket for undeliverable records |
| <a name="output_ecs_cluster_arn"></a> [ecs\_cluster\_arn](#output\_ecs\_cluster\_arn) | ARN of the ECS cluster |
| <a name="output_ecs_service_arn"></a> [ecs\_service\_arn](#output\_ecs\_service\_arn) | ARN of the ECS service running Debezium Server |
| <a name="output_image_uri"></a> [image\_uri](#output\_image\_uri) | Image the task runs, through the ECR pull-through cache |
| <a name="output_log_group_name"></a> [log\_group\_name](#output\_log\_group\_name) | CloudWatch log group of the Debezium task |
| <a name="output_namespace"></a> [namespace](#output\_namespace) | Table bucket namespace of the raw table |
| <a name="output_pipeline_id"></a> [pipeline\_id](#output\_pipeline\_id) | Identifier of the change producer (the ECS service ARN) |
| <a name="output_security_group_id"></a> [security\_group\_id](#output\_security\_group\_id) | Security group of the Debezium task. Admit it on the cluster's database port. |
| <a name="output_slot_name"></a> [slot\_name](#output\_slot\_name) | Name of the logical replication slot Debezium creates and reads |
| <a name="output_stream_arn"></a> [stream\_arn](#output\_stream\_arn) | ARN of the change stream |
| <a name="output_stream_name"></a> [stream\_name](#output\_stream\_name) | Name of the change stream |
| <a name="output_table_name"></a> [table\_name](#output\_table\_name) | Name of the raw streaming table |
| <a name="output_task_definition_arn"></a> [task\_definition\_arn](#output\_task\_definition\_arn) | ARN of the current task definition |
<!-- END_TF_DOCS -->
