# CDC External Example

A Development cluster prepared for a change data capture tool you run yourself (`cdc_config.mode = "external"`):

- logical replication on, with a 10 GiB WAL cap for replication slots
- a rotated `cdc_replicator` user with the `rds_replication` role and read access to `public`
- a publication `<prefix>_cdc` covering `public`
- PostgreSQL ingress for the tool's security group only

Point the tool at `writer_endpoint`, read credentials from `cdc_replication_secret_arn` at connect time (the
username alternates between `cdc_replicator` and `cdc_replicator_clone` across rotations), and subscribe it to
`cdc_publication_name`. The writer stays at 0.5 ACU instead of pausing while logical replication is on.
