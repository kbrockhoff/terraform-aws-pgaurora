# Proxy example

A UAT Aurora PostgreSQL cluster with one reader, fronted by the `modules/proxy` RDS Proxy.

- Two IAM app users: `orders_rw` (read-write) and `orders_ro` (read-only).
- The proxy uses IAM authentication end to end (`default_auth_scheme = "IAM_AUTH"`) and requires TLS.
  Clients generate an auth token for the proxy endpoint with `aws rds generate-db-auth-token` and need
  `rds-db:connect` on the ARNs in the `app_user_connect_arns` output.
- A read-only proxy endpoint routes to the reader.
- Password users are not supported through the proxy. They connect directly to the cluster endpoints.

```sh
terraform init
terraform plan
```
