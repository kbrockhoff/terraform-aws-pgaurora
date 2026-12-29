-- Built without blocking writes; CONCURRENTLY cannot run in a transaction (see the .sql.conf file)
CREATE INDEX CONCURRENTLY IF NOT EXISTS orders_status_idx ON orders (status);
