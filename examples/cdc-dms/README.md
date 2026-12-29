# CDC DMS Example

A Development cluster whose changes in the `public` schema are captured by AWS DMS and written as raw
change records to an Iceberg streaming table (`cdc_config.mode = "dms"`). The example creates its own S3
table bucket; in practice you pass your data lake's bucket.

Provisioned by the module: a `dms.t3.small` replication instance and task (initial load, then ongoing
changes), an on-demand Kinesis stream, a Kinesis channel delivering to `<namespace>.cdc_raw_dms`, a
dead-letter bucket, Secrets Manager and Kinesis interface endpoints, IAM roles and logs.

The table appears after the first delivery, about 5 minutes after the first change. Query it in Athena
through the S3 Tables catalog, or with the `cdc_changes_v` view in the root README. `remove_tables_on_destroy`
is on, so `terraform destroy` also removes the raw table.

The module creates the account-level `dms-vpc-role` and `dms-cloudwatch-logs-role`. If your account already
has them, set `cdc_config.dms.create_dms_service_roles = false`.
