-- migration_runs: one row per runner invocation (specs/003-schema-migrations architecture.md section 3).
--
-- One file, one operation per call, chosen by which psql variable is set:
--   -v op_create=1                                  create the table
--   -v op_sweep=1                                     mark running rows abandoned (lock held), print their run_id
--   -v op_start=1  (run_id mode git_commit bundle_sha256 actor run_url version_before)
--   -v op_finish=1 (run_id status version_before version_after applied error)
-- Every value arrives as a psql variable and is quoted with :'name', never interpolated into the text.
-- Always set: -v schema=<history schema>.

\set ON_ERROR_STOP 1
SET client_min_messages = warning;
-- Bounded: a run row blocked by another session fails fast instead of outliving RUN_TIMEOUT
SET statement_timeout = '30s';
SET lock_timeout = '10s';

\if :{?op_create}
CREATE TABLE IF NOT EXISTS :"schema".migration_runs (
  run_id          text PRIMARY KEY,
  mode            text NOT NULL CHECK (mode IN ('plan', 'validate', 'apply', 'repair', 'drift')),
  status          text NOT NULL CHECK (status IN ('running', 'ok', 'failed', 'lock_timeout', 'bundle_rejected',
                                                  'destructive_blocked', 'drift', 'abandoned')),
  git_commit      text,
  bundle_sha256   text,
  actor           text,
  run_url         text,
  version_before  text,
  version_after   text,
  applied         jsonb NOT NULL DEFAULT '[]'::jsonb,
  error           jsonb,
  started_at      timestamptz NOT NULL DEFAULT now(),
  ended_at        timestamptz
);
CREATE INDEX IF NOT EXISTS migration_runs_status_started_idx
  ON :"schema".migration_runs (status, started_at);
\endif

\if :{?op_sweep}
UPDATE :"schema".migration_runs
   SET status = 'abandoned',
       ended_at = now(),
       error = jsonb_build_object('message', 'run ended without reporting a result (killed or lost)')
 WHERE status = 'running'
RETURNING run_id;
\endif

\if :{?op_start}
INSERT INTO :"schema".migration_runs
  (run_id, mode, status, git_commit, bundle_sha256, actor, run_url, version_before, started_at)
VALUES
  (:'run_id', :'mode', 'running', NULLIF(:'git_commit', ''), NULLIF(:'bundle_sha256', ''),
   NULLIF(:'actor', ''), NULLIF(:'run_url', ''), NULLIF(:'version_before', ''), now())
ON CONFLICT (run_id) DO UPDATE
  SET mode = EXCLUDED.mode, status = 'running', git_commit = EXCLUDED.git_commit,
      bundle_sha256 = EXCLUDED.bundle_sha256, actor = EXCLUDED.actor, run_url = EXCLUDED.run_url,
      version_before = EXCLUDED.version_before, version_after = NULL, applied = '[]'::jsonb,
      error = NULL, started_at = now(), ended_at = NULL;
\endif

\if :{?op_finish}
UPDATE :"schema".migration_runs
   SET status = :'status',
       version_before = COALESCE(NULLIF(:'version_before', ''), version_before),
       version_after = NULLIF(:'version_after', ''),
       applied = COALESCE(NULLIF(:'applied', '')::jsonb, '[]'::jsonb),
       error = NULLIF(:'error', '')::jsonb,
       ended_at = now()
 WHERE run_id = :'run_id';
\endif
