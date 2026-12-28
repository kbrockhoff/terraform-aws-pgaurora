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
}
