-- Repeatable: re-applied whenever this file changes, after the versioned migrations
CREATE OR REPLACE VIEW orders_summary AS
SELECT status, count(*) AS orders, max(created_at) AS last_created_at
FROM orders
GROUP BY status;
