# Real providers: tests plan against a live AWS session (AWS_PROFILE or CI's OIDC role).
provider "aws" {
  region = "us-east-1"
}

variables {
  name_prefix               = "test"
  subnet_ids                = ["subnet-a", "subnet-b"]
  vpc_id                    = "vpc-1"
  cluster_security_group_id = "sg-0aaaaaaaaaaaaaaaa"
  master_secret_arn         = "arn:aws:secretsmanager:us-east-1:123456789012:secret:rds!cluster-1"
  kms_key_arn               = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
}

run "rotated_passwords_are_alphanumeric" {
  command = plan
  module {
    source = "./modules/password-rotator"
  }

  assert {
    condition     = local.exclude_punctuation == "true"
    error_message = "Rotated passwords are letters and digits only, because DMS rejects some punctuation"
  }

  assert {
    condition     = aws_vpc_security_group_egress_rule.secretsmanager[0].cidr_ipv4 == "0.0.0.0/0"
    error_message = "Without explicit CIDR blocks the rotator reaches Secrets Manager through any route"
  }
}
