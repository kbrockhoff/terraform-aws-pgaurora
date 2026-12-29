# ----
# Dead-letter bucket for records the channel cannot deliver (required by the channel)
# ----

resource "aws_s3_bucket" "dlq" {
  #checkov:skip=CKV_AWS_18:Access logging adds nothing for a bucket written only by the channel role
  #checkov:skip=CKV2_AWS_62:Dead letters are triaged on alarm (DLQDeliverySuccess); no event consumer exists
  #checkov:skip=CKV_AWS_144:Cross-region replication is not needed for transient dead letters
  count = var.enabled ? 1 : 0

  bucket_prefix = "${local.base_name}-dlq-"
  force_destroy = true

  tags = merge(local.data_tags, {
    Name = "${local.base_name}-dlq"
  })
}

resource "aws_s3_bucket_public_access_block" "dlq" {
  count = var.enabled ? 1 : 0

  bucket                  = aws_s3_bucket.dlq[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "dlq" {
  count = var.enabled ? 1 : 0

  bucket = aws_s3_bucket.dlq[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "dlq" {
  count = var.enabled ? 1 : 0

  bucket = aws_s3_bucket.dlq[0].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "dlq" {
  count = var.enabled ? 1 : 0

  bucket = aws_s3_bucket.dlq[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "dlq" {
  count = var.enabled ? 1 : 0

  bucket = aws_s3_bucket.dlq[0].id

  rule {
    id     = "expire-dead-letters"
    status = "Enabled"
    filter {}
    expiration {
      days = 90
    }
    noncurrent_version_expiration {
      noncurrent_days = 7
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_iam_policy_document" "dlq" {
  count = var.enabled ? 1 : 0

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [aws_s3_bucket.dlq[0].arn, "${aws_s3_bucket.dlq[0].arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "dlq" {
  count = var.enabled ? 1 : 0

  bucket = aws_s3_bucket.dlq[0].id
  policy = data.aws_iam_policy_document.dlq[0].json

  depends_on = [aws_s3_bucket_public_access_block.dlq]
}
