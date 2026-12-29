-- Unqualified names resolve in the managed schemas (app); the history tables are in schema_migrations
CREATE TABLE orders (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id bigint NOT NULL,
  status      text NOT NULL DEFAULT 'new',
  legacy_code text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
