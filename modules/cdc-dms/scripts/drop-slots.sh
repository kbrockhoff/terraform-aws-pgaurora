#!/bin/sh
# Drops the pipeline's logical replication slots through the RDS Data API after the pipeline is
# deleted (FR-021), so an abandoned slot cannot hold WAL on the cluster. Waits up to 5 minutes for the
# producer to disconnect. A missing cluster or slot is not an error.
#
# Inputs (environment):
#   CLUSTER_ARN, SECRET_ARN (master secret), DATABASE, REGION
#   SLOT_CONDITION  SQL condition on pg_replication_slots selecting this pipeline's slots
#   PRE_SQL         optional statements, separated by lines holding only "--", run first; with
#                   SLOT_CONDITION unset the script runs only these (for example to record slot names)
#   EXTRA_SQL       optional statement run afterwards (for example dropping an offsets table)
# Requires AWS CLI v2.
set -eu

: "${CLUSTER_ARN:?}" "${SECRET_ARN:?}" "${DATABASE:?}" "${REGION:?}"

# Printed by run instead of a result when the cluster or its Data API no longer exists
GONE="__cluster_gone__"

sql() {
  query=$1
  shift
  aws rds-data execute-statement --region "$REGION" --resource-arn "$CLUSTER_ARN" \
    --secret-arn "$SECRET_ARN" --database "$DATABASE" --sql "$query" "$@"
}

run() {
  # Retries while the cluster resumes. Runs in a command substitution, so it cannot end the script
  # itself: a missing cluster prints $GONE and the caller stops.
  waited=0
  while :; do
    if out=$(sql "$@" 2>&1); then
      printf '%s' "$out"
      return 0
    fi
    case "$out" in
      *DBClusterNotFoundFault* | *"not found"* | *ResourceNotFoundException* | *BadRequestException*"HttpEndpoint"*)
        printf '%s' "$GONE"
        return 0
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

gone() {
  echo "Cluster or Data API not available; nothing to clean up." >&2
  exit 0
}

if [ -n "${PRE_SQL:-}" ]; then
  statement=""
  # A trailing separator flushes the last statement
  printf '%s\n--\n' "$PRE_SQL" | while IFS= read -r line; do
    if [ "$line" = "--" ]; then
      if [ -n "$statement" ]; then
        result=$(run "$statement")
        [ "$result" = "$GONE" ] && exit 3
      fi
      statement=""
    else
      statement="${statement}${line}
"
    fi
  done || { [ $? -eq 3 ] && gone; exit 1; }
fi

[ -n "${SLOT_CONDITION:-}" ] || exit 0

waited=0
while :; do
  active=$(run "SELECT count(*) FROM pg_replication_slots WHERE active AND (${SLOT_CONDITION})" \
    --query 'records[0][0].longValue' --output text)
  [ "$active" = "$GONE" ] && gone
  [ "$active" = "0" ] && break
  if [ "$waited" -ge 300 ]; then
    echo "A replication slot is still in use after 5 minutes; leaving it in place." >&2
    exit 1
  fi
  sleep 15
  waited=$((waited + 15))
done

result=$(run "SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots WHERE NOT active AND (${SLOT_CONDITION})")
[ "$result" = "$GONE" ] && gone
if [ -n "${EXTRA_SQL:-}" ]; then
  result=$(run "$EXTRA_SQL")
  [ "$result" = "$GONE" ] && gone
fi
echo "Replication slots removed."
