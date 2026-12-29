#!/bin/sh
# Creates the table-bucket namespace before delivery starts, and the table itself when TABLE_METADATA
# is set (Firehose delivery); a channel creates its own streaming table. Removes the table when the
# pipeline is destroyed. The table is outside Terraform state either way, so it can be kept.
#
# Usage: table-lifecycle.sh create | destroy
# Inputs (environment):
#   REGION, TABLE_BUCKET_ARN, NAMESPACE, TABLE_NAME
#   REMOVE_TABLE  "true" to delete the table (and the namespace, if then empty) on destroy
#   TABLE_METADATA  optional: S3 Tables CreateTable metadata JSON ({"iceberg":{"schemaV2":...}}); creates
#                   the table, encrypted with KMS_KEY_ARN, if it does not exist yet
# Requires AWS CLI v2.
set -eu

: "${REGION:?}" "${TABLE_BUCKET_ARN:?}" "${NAMESPACE:?}" "${TABLE_NAME:?}"

tolerate() {
  # Runs a command, treating the named error codes as success
  codes=$1
  shift
  if out=$("$@" 2>&1); then
    return 0
  fi
  for code in $codes; do
    case "$out" in
      *"$code"*) return 0 ;;
    esac
  done
  echo "$out" >&2
  return 1
}

case "${1:-}" in
  create)
    tolerate "ConflictException" \
      aws s3tables create-namespace --region "$REGION" --table-bucket-arn "$TABLE_BUCKET_ARN" --namespace "$NAMESPACE"
    echo "Namespace ${NAMESPACE} is ready."
    if [ -n "${TABLE_METADATA:-}" ]; then
      : "${KMS_KEY_ARN:?}"
      tolerate "ConflictException" \
        aws s3tables create-table --region "$REGION" --table-bucket-arn "$TABLE_BUCKET_ARN" \
        --namespace "$NAMESPACE" --name "$TABLE_NAME" --format ICEBERG --metadata "$TABLE_METADATA" \
        --encryption-configuration "sseAlgorithm=aws:kms,kmsKeyArn=${KMS_KEY_ARN}"
      echo "Table ${NAMESPACE}.${TABLE_NAME} is ready."
    fi
    ;;
  destroy)
    if [ "${REMOVE_TABLE:-false}" != "true" ]; then
      echo "Keeping table ${NAMESPACE}.${TABLE_NAME} (remove_tables_on_destroy is false)."
      exit 0
    fi
    tolerate "NotFoundException" \
      aws s3tables delete-table --region "$REGION" --table-bucket-arn "$TABLE_BUCKET_ARN" --namespace "$NAMESPACE" --name "$TABLE_NAME"
    # Fails harmlessly while other tables remain in the namespace
    tolerate "NotFoundException ConflictException BadRequestException" \
      aws s3tables delete-namespace --region "$REGION" --table-bucket-arn "$TABLE_BUCKET_ARN" --namespace "$NAMESPACE"
    echo "Removed table ${NAMESPACE}.${TABLE_NAME}."
    ;;
  *)
    echo "usage: $0 create|destroy" >&2
    exit 2
    ;;
esac
