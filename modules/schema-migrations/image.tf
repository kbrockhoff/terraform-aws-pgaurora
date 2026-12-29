# ----
# Runner image supply: an ECR pull-through cache of ECR Public, so tasks pull the module's pinned
# runner image privately, with no credentials (public.ecr.aws needs none) and no image build.
# ----

resource "aws_ecr_pull_through_cache_rule" "ecr_public" {
  count = var.enabled && local.use_pull_through && var.runner.create_pull_through_cache_rule ? 1 : 0

  ecr_repository_prefix = local.repository_prefix
  upstream_registry_url = "public.ecr.aws"
}

# Settings for the repositories the cache creates on first pull
resource "aws_ecr_repository_creation_template" "ecr_public" {
  count = var.enabled && local.use_pull_through && var.runner.create_pull_through_cache_rule ? 1 : 0

  prefix               = local.repository_prefix
  description          = "Cached ECR Public runner images for ${var.name_prefix} schema migrations"
  applied_for          = ["PULL_THROUGH_CACHE"]
  image_tag_mutability = "IMMUTABLE"

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.kms_key_arn
  }

  lifecycle_policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the 5 most recent images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 5
      }
      action = { type = "expire" }
    }]
  })

  resource_tags = local.tags

  # A template that sets a customer managed key or tags needs a role ECR assumes to create the
  # repository; without it the first pull fails with "not found"
  custom_role_arn = aws_iam_role.repository_creation[0].arn

  depends_on = [aws_iam_role_policy.repository_creation]
}

data "aws_iam_policy_document" "repository_creation_assume" {
  count = var.enabled && local.use_pull_through && var.runner.create_pull_through_cache_rule ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecr.${local.dns_suffix}"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "repository_creation" {
  count = var.enabled && local.use_pull_through && var.runner.create_pull_through_cache_rule ? 1 : 0

  name               = "${local.base_name}-ecr"
  description        = "ECR creates the ${var.name_prefix} runner image cache repositories with the module key and tags"
  assume_role_policy = data.aws_iam_policy_document.repository_creation_assume[0].json

  tags = merge(local.tags, {
    Name = "${local.base_name}-ecr"
  })
}

# https://docs.aws.amazon.com/AmazonECR/latest/userguide/repository-creation-templates-custom.html,
# scoped to the cache prefix and the module key
data "aws_iam_policy_document" "repository_creation" {
  count = var.enabled && local.use_pull_through && var.runner.create_pull_through_cache_rule ? 1 : 0

  statement {
    sid       = "CreateCacheRepositories"
    effect    = "Allow"
    actions   = ["ecr:CreateRepository", "ecr:PutLifecyclePolicy", "ecr:TagResource"]
    resources = ["arn:${local.partition}:ecr:${local.region}:${local.account_id}:repository/${local.repository_prefix}/*"]
  }

  statement {
    sid       = "EncryptWithModuleKey"
    effect    = "Allow"
    actions   = ["kms:CreateGrant", "kms:DescribeKey", "kms:RetireGrant"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "repository_creation" {
  count = var.enabled && local.use_pull_through && var.runner.create_pull_through_cache_rule ? 1 : 0

  name   = "create-repositories"
  role   = aws_iam_role.repository_creation[0].id
  policy = data.aws_iam_policy_document.repository_creation[0].json
}
