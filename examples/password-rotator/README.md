# Password rotator example

Uses `modules/password-rotator` on its own. The root module creates the rotator automatically for
`auth = "password"` app users, so you only need this pattern for database users the module does not manage.

- A Development cluster from the root module.
- The rotation function, deployed from the AWS Serverless Application Repository
  (`SecretsManagerRDSPostgreSQLRotationMultiUser`, the alternating-users strategy).
- An ingress rule admitting the function to the cluster security group.
- A consumer-managed secret with an `aws_secretsmanager_secret_rotation` that uses the function.

Store the user's current credentials in the secret (JSON with `engine`, `host`, `port`, `dbname`, `username`,
`password` and `masterarn`) before the first rotation. The function then creates and alternates `<user>_clone`.
The submodule pins the application version (`application_version`, default `1.1.770`).

```sh
terraform init
terraform plan
```
