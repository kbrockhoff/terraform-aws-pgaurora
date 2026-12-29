-- Run lock (FR-013). Sent to a psql coprocess whose session holds the lock for the whole run; closing
-- the session (normally, or because the task died) releases it.
-- The key is the database, not the history schema: every instance and history schema on one database
-- shares one lock, so no two runs change the same database at once.
-- psql variable: wait_s. psql does not expand variables inside dollar quotes, so it passes through a
-- custom setting.
SELECT set_config('pgaurora.lock_key', 'pgaurora-migrate:' || current_database(), false),
       set_config('pgaurora.lock_wait_s', :'wait_s', false);
DO $$
DECLARE
  deadline timestamptz := clock_timestamp()
    + make_interval(secs => current_setting('pgaurora.lock_wait_s')::double precision);
  remaining double precision;
BEGIN
  LOOP
    EXIT WHEN pg_try_advisory_lock(hashtext(current_setting('pgaurora.lock_key')));
    -- No attempt after the deadline: sleep at most until it, then give up if the lock is still taken
    remaining := extract(epoch FROM deadline - clock_timestamp());
    IF remaining <= 0 THEN
      RAISE EXCEPTION USING ERRCODE = '55P03', MESSAGE = 'pgaurora: migration lock timeout';
    END IF;
    PERFORM pg_sleep(least(5, remaining));
  END LOOP;
END
$$;
\echo LOCKED
