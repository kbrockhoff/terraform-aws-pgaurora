#!/bin/sh
# Runs the module's initial SQL setup through the RDS Data API (FR-016 - FR-018).
#
# Inputs (environment):
#   CLUSTER_ARN  ARN of the Aurora cluster (Data API enabled)
#   SECRET_ARN   ARN of the master user secret
#   DATABASE     database to run the statements in
#   REGION       AWS region of the cluster
#   STATEMENTS   newline-separated list of base64-encoded SQL statements, in order
#
# Nothing is written to disk. Statements contain no credentials. Requires AWS CLI v2.
set -eu

: "${CLUSTER_ARN:?}" "${SECRET_ARN:?}" "${DATABASE:?}" "${REGION:?}" "${STATEMENTS:?}"

MAX_WAIT_SECONDS=300

cluster_id=${CLUSTER_ARN##*:}
echo "Waiting for cluster ${cluster_id} to be available..."
aws rds wait db-cluster-available --region "$REGION" --db-cluster-identifier "$cluster_id"

run_statement() {
  sql=$1
  delay=2
  waited=0
  while :; do
    if err=$(aws rds-data execute-statement \
      --region "$REGION" \
      --resource-arn "$CLUSTER_ARN" \
      --secret-arn "$SECRET_ARN" \
      --database "$DATABASE" \
      --sql "$sql" 2>&1 >/dev/null); then
      return 0
    fi
    case "$err" in
      *DatabaseResumingException* | *StatementTimeoutException* | *ThrottlingException* | \
        *ServiceUnavailableError* | *TooManyRequests* | *"Communications link failure"*)
        if [ "$waited" -ge "$MAX_WAIT_SECONDS" ]; then
          echo "Gave up retrying after ${waited}s: $err" >&2
          return 1
        fi
        sleep "$delay"
        waited=$((waited + delay))
        delay=$((delay * 2))
        if [ "$delay" -gt 30 ]; then delay=30; fi
        ;;
      *)
        echo "$err" >&2
        return 1
        ;;
    esac
  done
}

index=0
printf '%s\n' "$STATEMENTS" | while IFS= read -r encoded; do
  [ -n "$encoded" ] || continue
  index=$((index + 1))
  sql=$(printf '%s' "$encoded" | base64 --decode)
  if ! run_statement "$sql"; then
    echo "Initial SQL setup failed at statement ${index}." >&2
    exit 1
  fi
done

echo "Initial SQL setup complete."
