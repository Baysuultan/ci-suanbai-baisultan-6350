# ADR 0003: Self-hosted MySQL, async GTID replication, scripted manual failover

**Status:** accepted

## Context
The variant gives `db_engine = mysql` on VMs, RPO 1 h and RTO 30 min. Managed RDS is not allowed.

## Decision
- MySQL from Ubuntu 24.04 packages: the primary runs on t3.micro in db-a (`10.93.20.10`), the replica on t3.micro in db-b (`10.93.21.10`).
- Asynchronous binlog replication with GTID auto-positioning over TLS (`SOURCE_SSL=1`), done by a `repl` user that is only allowed from the db subnets.
- Data lives on a separate encrypted gp3 volume at `/var/lib/mysql`. DLM takes snapshots every hour and keeps them 30 days. `mysqldump` runs every hour to `s3://…-files/backups/`, with a lifecycle rule that keeps 30 days.
- Failover is a script (`scripts/drills/db-failover.sh`): stop the primary, promote the replica (`RESET REPLICA ALL`, `read_only=OFF` persisted), switch `DB_URL` in the ConfigMap, then restart the pods.

## Alternatives considered
- Semi-synchronous replication: no data loss on failover, but higher write latency, and writes stall when the replica is down.
- Orchestrator or MySQL Router with InnoDB Cluster: automatic failover, but 3 nodes, more RAM than t3.micro has, and much more complexity.
- RDS Multi-AZ: forbidden by the assignment. It is in the comparison table of the report.

## Consequences
- RPO: with async replication, failover loses at most the seconds of lag shown on the dashboard and alarmed at 300 s. If both MySQL VMs are lost, the hourly dump and snapshot keep loss at 1 h or less.
- RTO: the scripted promotion takes minutes, well under 30 minutes. The drill measures the real number.
- Failback is manual: rebuild the old primary as a replica, or recreate both with Terraform.
