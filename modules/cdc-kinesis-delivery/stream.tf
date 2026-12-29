# ----
# Shared change stream (FR-026, FR-028): on-demand, encrypted with the parent key
# ----

resource "aws_kinesis_stream" "this" {
  count = var.enabled ? 1 : 0

  name             = local.stream_name
  retention_period = var.stream_retention_hours
  encryption_type  = "KMS"
  kms_key_id       = var.kms_key_arn

  # A channel can only read an on-demand stream
  stream_mode_details {
    stream_mode = "ON_DEMAND"
  }

  tags = merge(local.data_tags, {
    Name = local.stream_name
  })
}

# Read access for additional consumers of the change stream
data "aws_iam_policy_document" "stream" {
  count = var.enabled && length(var.subscriber_principal_arns) > 0 ? 1 : 0

  statement {
    sid    = "AllowSubscribers"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = var.subscriber_principal_arns
    }
    actions = [
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:GetRecords",
      "kinesis:GetShardIterator",
      "kinesis:ListShards",
      "kinesis:SubscribeToShard",
    ]
    resources = [aws_kinesis_stream.this[0].arn]
  }
}

resource "aws_kinesis_resource_policy" "stream" {
  count = var.enabled && length(var.subscriber_principal_arns) > 0 ? 1 : 0

  resource_arn = aws_kinesis_stream.this[0].arn
  policy       = data.aws_iam_policy_document.stream[0].json
}
