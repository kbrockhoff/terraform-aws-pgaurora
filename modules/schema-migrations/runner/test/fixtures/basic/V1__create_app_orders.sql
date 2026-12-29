CREATE TABLE orders (
  id bigint PRIMARY KEY,
  status text NOT NULL DEFAULT 'new',
  note text DEFAULT '${not_a_placeholder}',
  legacy text
);
