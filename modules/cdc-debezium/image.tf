# ----
# Image supply (FR-029): an ECR pull-through cache for quay.io, so the task pulls the upstream image
# privately with no NAT and no image build. The cache rule is registry-wide but uniquely prefixed.
# ----

resource "aws_ecr_pull_through_cache_rule" "quay" {
  count = var.enabled && var.image.create_pull_through_cache_rule ? 1 : 0

  ecr_repository_prefix = local.repository_prefix
  upstream_registry_url = "quay.io"
}

# Settings for the repositories the cache creates on first pull
resource "aws_ecr_repository_creation_template" "quay" {
  count = var.enabled && var.image.create_pull_through_cache_rule ? 1 : 0

  prefix               = local.repository_prefix
  description          = "Cached quay.io images for ${var.name_prefix} CDC"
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

  resource_tags = var.tags

  # A template that sets a customer managed key or tags needs a role ECR assumes to create the
  # repository; without it the first pull fails with "not found"
  custom_role_arn = aws_iam_role.repository_creation[0].arn

  depends_on = [aws_iam_role_policy.repository_creation]
}

data "aws_iam_policy_document" "repository_creation_assume" {
  count = var.enabled && var.image.create_pull_through_cache_rule ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecr.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "repository_creation" {
  count = var.enabled && var.image.create_pull_through_cache_rule ? 1 : 0

  name               = "${local.base_name}-ecr"
  description        = "ECR creates the ${var.name_prefix} pull-through cache repositories with the module key and tags"
  assume_role_policy = data.aws_iam_policy_document.repository_creation_assume[0].json

  tags = merge(var.tags, {
    Name = "${local.base_name}-ecr"
  })
}

# https://docs.aws.amazon.com/AmazonECR/latest/userguide/repository-creation-templates-custom.html,
# scoped to the cache prefix and the module key
data "aws_iam_policy_document" "repository_creation" {
  count = var.enabled && var.image.create_pull_through_cache_rule ? 1 : 0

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
  count = var.enabled && var.image.create_pull_through_cache_rule ? 1 : 0

  name   = "create-repositories"
  role   = aws_iam_role.repository_creation[0].id
  policy = data.aws_iam_policy_document.repository_creation[0].json
}
