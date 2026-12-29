-- pgaurora:allow-destructive legacy unused
ALTER TABLE orders DROP COLUMN legacy;
SELECT 'a\b', $$ \x $$;
