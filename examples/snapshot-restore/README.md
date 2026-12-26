# Snapshot Restore Example

Creates an Aurora PostgreSQL cluster from a cluster snapshot with `cluster_config.snapshot_identifier`.

By default the example is self-contained: it creates a source cluster (`<name_prefix>-src`), takes a manual
snapshot of it (`<name_prefix>-seed`), and restores a second cluster (`<name_prefix>`) from that snapshot. Set
`snapshot_identifier` to the ID or ARN of an existing snapshot, including one shared from another account, to
skip the source cluster and restore from it instead.

The restored cluster:

- keeps the snapshot's databases and master username, and has RDS manage the master password from then on;
- is re-encrypted with its own module KMS key;
- runs the initial SQL setup (here, the IAM user `app_rw`) in `database_name`, which must be a database in the
  snapshot;
- must use the snapshot's PostgreSQL major version in `engine_version`. The module checks this before it
  creates the cluster.

The snapshot's ARN is unknown until it exists, so the example passes it to the module inside a string template
(`"arn:${trimprefix(..., "arn:")}"`). Terraform knows a template is never null, so the module can plan the
restore and reads the snapshot during apply.

Changing `snapshot_identifier` after the cluster exists is ignored. Use
`terraform apply -replace='module.main.aws_rds_cluster.main[0]'` to rebuild from a different snapshot.

On destroy, the restored cluster is deleted first, then the manual snapshot and the source cluster.
