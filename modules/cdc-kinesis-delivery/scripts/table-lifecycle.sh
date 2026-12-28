#!/bin/sh
# Creates the table-bucket namespace before the channel starts, and removes the channel-created table
# when the pipeline is destroyed. The streaming table is created by the channel on first delivery, so
# it is outside Terraform state.
#
# Usage: table-lifecycle.sh create | destroy
# Inputs (environment):
#   REGION, TABLE_BUCKET_ARN, NAMESPACE, TABLE_NAME
#   REMOVE_TABLE  "true" to delete the table (and the namespace, if then empty) on destroy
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
