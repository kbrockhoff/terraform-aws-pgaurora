-- Test database setup for compose.yaml (postgres runs it once, on an empty data directory).
-- The same role and schemas run.sh creates before each case.
CREATE ROLE schema_migrator LOGIN PASSWORD 'migrator';
CREATE SCHEMA app AUTHORIZATION schema_migrator;
CREATE SCHEMA schema_migrations AUTHORIZATION schema_migrator;
