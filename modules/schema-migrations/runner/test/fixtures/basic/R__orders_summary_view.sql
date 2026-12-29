CREATE OR REPLACE VIEW orders_summary AS SELECT status, count(*) AS n FROM orders GROUP BY status;
