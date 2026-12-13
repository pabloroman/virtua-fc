-- Postgres role used by Grafana Alloy on the production box.
--
-- Run once as the database owner (on Forge: `sudo -u postgres psql -d <db>`),
-- after replacing the password. Then put the same password in VIRTUAFC_PG_DSN
-- in /etc/default/alloy.
--
-- The role is read-only and column-scoped: it can see exactly the columns the
-- queries in ops/grafana/alloy/virtuafc-queries.yaml use, and nothing personal
-- (no emails, password hashes, names, sessions, or job payloads). If you add a
-- query that needs another column, grant that column here too.

CREATE ROLE alloy_monitor LOGIN PASSWORD 'CHANGE-ME-to-something-long';
ALTER ROLE alloy_monitor SET default_transaction_read_only = on;
ALTER ROLE alloy_monitor CONNECTION LIMIT 3;

-- Built-in role for database health metrics (connections, size, locks, ...).
GRANT pg_monitor TO alloy_monitor;

DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO alloy_monitor', current_database());
END
$$;
GRANT USAGE ON SCHEMA public TO alloy_monitor;

GRANT SELECT (id, created_at, is_admin) ON users TO alloy_monitor;

GRANT SELECT (
    id, user_id, game_mode, created_at, updated_at, deleting_at,
    matchday_advancing_at, career_actions_processing_at,
    season_transitioning_at, remaining_batches_processing_at
) ON games TO alloy_monitor;

GRANT SELECT (user_id, event, occurred_at) ON activation_events TO alloy_monitor;
GRANT SELECT (user_id, logged_in_at) ON device_sessions TO alloy_monitor;
GRANT SELECT (id, failed_at) ON failed_jobs TO alloy_monitor;
