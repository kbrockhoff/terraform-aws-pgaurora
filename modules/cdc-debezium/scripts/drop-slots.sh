#!/bin/sh
# Drops the pipeline's logical replication slots through the RDS Data API after the pipeline is
# deleted (FR-021), so an abandoned slot cannot hold WAL on the cluster. Waits up to 5 minutes for the
# producer to disconnect. A missing cluster or slot is not an error.
#
# Inputs (environment):
#   CLUSTER_ARN, SECRET_ARN (master secret), DATABASE, REGION
#   SLOT_CONDITION  SQL condition on pg_replication_slots selecting this pipeline's slots
#   EXTRA_SQL       optional statement run afterwards (for example dropping an offsets table)
# Requires AWS CLI v2.
set -eu

: "${CLUSTER_ARN:?}" "${SECRET_ARN:?}" "${DATABASE:?}" "${REGION:?}" "${SLOT_CONDITION:?}"

sql() {
  query=$1
  shift
  aws rds-data execute-statement --region "$REGION" --resource-arn "$CLUSTER_ARN" \
    --secret-arn "$SECRET_ARN" --database "$DATABASE" --sql "$query" "$@"
}

run() {
  # Retries while the cluster resumes; gives up quietly when the cluster no longer exists
  waited=0
  while :; do
    if out=$(sql "$@" 2>&1); then
      printf '%s' "$out"
      return 0
    fi
    case "$out" in
      *DBClusterNotFoundFault* | *"not found"* | *ResourceNotFoundException* | *BadRequestException*"HttpEndpoint"*)
        echo "Cluster or Data API not available; nothing to clean up." >&2
        exit 0
        ;;
      *DatabaseResumingException* | *StatementTimeoutException* | *ThrottlingException* | *"Communications link failure"*)
        if [ "$waited" -ge 300 ]; then
          echo "$out" >&2
          return 1
        fi
        sleep 10
        waited=$((waited + 10))
        ;;
      *)
        echo "$out" >&2
        return 1
        ;;
    esac
  done
}

waited=0
while :; do
  active=$(run "SELECT count(*) FROM pg_replication_slots WHERE active AND (${SLOT_CONDITION})" \
    --query 'records[0][0].longValue' --output text)
  [ "$active" = "0" ] && break
  if [ "$waited" -ge 300 ]; then
    echo "A replication slot is still in use after 5 minutes; leaving it in place." >&2
    exit 1
  fi
  sleep 15
  waited=$((waited + 15))
done

run "SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots WHERE NOT active AND (${SLOT_CONDITION})" >/dev/null
if [ -n "${EXTRA_SQL:-}" ]; then
  run "$EXTRA_SQL" >/dev/null
fi
echo "Replication slots removed."
