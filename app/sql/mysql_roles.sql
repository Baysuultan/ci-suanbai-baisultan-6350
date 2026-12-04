-- Least-privilege users for the self-hosted MySQL of ci-suanbai-baisultan-6350.
-- In the cloud this is applied automatically by
-- terraform/modules/database/templates/mysql.sh.tftpl with passwords read from
-- SSM Parameter Store. This file documents the same statements for local use;
-- the passwords below are placeholders, never real ones.

-- Server-side password policy (variant: min length 14, NO symbol required):
INSTALL COMPONENT 'file://component_validate_password';
SET PERSIST validate_password.length             = 14;
SET PERSIST validate_password.policy             = 'MEDIUM';
SET PERSIST validate_password.mixed_case_count   = 1;
SET PERSIST validate_password.number_count       = 1;
SET PERSIST validate_password.special_char_count = 0;

CREATE DATABASE IF NOT EXISTS campus;

-- admin: schema owner, local only (operators use SSM Session Manager), never used by the app.
CREATE USER 'admin'@'localhost' IDENTIFIED BY 'PlaceholderAdmin2026';
-- app_rw / app_ro: only from the app subnets 10.93.10.0/24 + 10.93.11.0/24.
CREATE USER 'app_rw'@'10.93.10.0/255.255.254.0' IDENTIFIED BY 'PlaceholderReadWrite2026' WITH MAX_USER_CONNECTIONS 60;
CREATE USER 'app_ro'@'10.93.10.0/255.255.254.0' IDENTIFIED BY 'PlaceholderReadOnly2026' WITH MAX_USER_CONNECTIONS 10;
-- repl: only from the db subnets, TLS required.
CREATE USER 'repl'@'10.93.20.0/255.255.254.0' IDENTIFIED BY 'PlaceholderReplica2026' REQUIRE SSL;
-- mysqlbackup: OS user of the backup timer, unix-socket auth, no password.
CREATE USER 'mysqlbackup'@'localhost' IDENTIFIED WITH auth_socket;

GRANT ALL PRIVILEGES ON campus.* TO 'admin'@'localhost';
-- CREATE/ALTER/INDEX because the app creates its tables on startup;
-- drop them once tables are managed by migrations run as admin.
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, REFERENCES ON campus.* TO 'app_rw'@'10.93.10.0/255.255.254.0';
GRANT SELECT ON campus.* TO 'app_ro'@'10.93.10.0/255.255.254.0';
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'10.93.20.0/255.255.254.0';
GRANT SELECT, SHOW VIEW, TRIGGER, EVENT, LOCK TABLES, PROCESS, REPLICATION CLIENT ON *.* TO 'mysqlbackup'@'localhost';

-- Expected denials (evidence for the report, see scripts/drills/db-checks.sh):
--   app_rw: DROP TABLE campus.items          -> ERROR 1142 (DROP command denied)
--   app_ro: INSERT INTO campus.items ...      -> ERROR 1142 (INSERT command denied)
--   CREATE USER x IDENTIFIED BY 'Short1abc'  -> ERROR 1819 (does not satisfy the policy)
