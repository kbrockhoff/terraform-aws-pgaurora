# Builds result.json (schema_version 1) for one run. Called with jq -n and these arguments:
#   --arg run_id instance mode status reason git_commit bundle_sha256 actor run_url
#         version_before version_after artifact_error started_at ended_at
#   --slurpfile pending applied destructive not_validated error   (each file holds one JSON value)
# The result carries file names, versions, statuses and error positions. It never carries row data.

def nz: if . == "" then null else . end;
def one($x): if ($x | length) == 0 then null else $x[0] end;

{
  schema_version: 1,
  run_id: $run_id,
  instance: ($instance | nz),
  mode: $mode,
  status: $status,
  reason: ($reason | nz),
  git_commit: ($git_commit | nz),
  bundle_sha256: ($bundle_sha256 | nz),
  actor: ($actor | nz),
  run_url: ($run_url | nz),
  version_before: ($version_before | nz),
  version_after: ($version_after | nz),
  # Set when apply committed its migrations but its schema snapshot could not be taken or uploaded
  artifact_error: ($artifact_error | nz),
  started_at: $started_at,
  ended_at: $ended_at,
  pending: (one($pending) // []),
  applied: (one($applied) // []),
  destructive: (one($destructive) // []),
  not_validated: (one($not_validated) // []),
  error: one($error)
}
