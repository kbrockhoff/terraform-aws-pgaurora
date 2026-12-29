-- Run lock (FR-013). Sent to a psql coprocess whose session holds the lock for the whole run; closing
-- the session (normally, or because the task died) releases it.
-- psql variables: schema, wait_s. psql does not expand variables inside dollar quotes, so they pass
-- through custom settings.
SELECT set_config('pgaurora.lock_key', 'pgaurora-migrate:' || :'schema', false),
       set_config('pgaurora.lock_wait_s', :'wait_s', false);
DO $$
DECLARE
  deadline timestamptz := clock_timestamp()
    + make_interval(secs => current_setting('pgaurora.lock_wait_s')::double precision);
BEGIN
  LOOP
    EXIT WHEN pg_try_advisory_lock(hashtext(current_setting('pgaurora.lock_key')));
    IF clock_timestamp() >= deadline THEN
      RAISE EXCEPTION USING ERRCODE = '55P03', MESSAGE = 'pgaurora: migration lock timeout';
    END IF;
    PERFORM pg_sleep(5);
  END LOOP;
END
$$;
\echo LOCKED
