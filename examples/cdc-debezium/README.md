# CDC Debezium Example

A Development cluster whose changes in the `public` schema are captured by Debezium Server and written as
raw change records to an Iceberg streaming table (`cdc_config.mode = "debezium"`). The example creates its
own S3 table bucket; in practice you pass your data lake's bucket.

Provisioned by the module: one Debezium Server task (the unmodified `quay.io/debezium/server` image, pulled
through an ECR pull-through cache) on ECS Fargate ARM64, a weekly forced redeploy that picks up the rotated
credential, an on-demand Kinesis stream, a Kinesis channel delivering to `<namespace>.cdc_raw_debezium`, a
dead-letter bucket, interface endpoints (Secrets Manager, Kinesis, Logs, ECR) and an S3 gateway endpoint,
IAM roles and logs.

The table appears after the first delivery, about 5 minutes after the first change. `remove_tables_on_destroy`
is on, so `terraform destroy` also removes the raw table.
