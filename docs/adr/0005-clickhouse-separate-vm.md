# ADR 0005: ClickHouse on its own VM in the db tier

**Status:** accepted

## Context
`clickhouse_required = yes`. The app writes one event per write to `CLICKHOUSE_URL`, and failures never break requests.

## Decision
A single ClickHouse server (official apt repository) on a t3.small in db subnet a (`10.93.20.20`). It listens on the private IP only. The SG allows 8123 from the node SG, and the NACL allows 8123 from the app subnets. User `analytics` is limited to `10.93.10.0/23` and the `campus` database. Its password comes from SSM and is stored as SHA-256.

## Alternatives considered
- ClickHouse in the k3s cluster: the assignment keeps data stores out of the cluster, and on 2 GB nodes it would compete with the app.
- Co-located on the MySQL VMs: t3.micro has too little RAM for both.
- ClickHouse Cloud: managed and outside the VPC, and not self-hosted.

## Consequences
- There is no replication for analytics. Losing the VM loses only event history, which is acceptable because analytics are not on the critical path and the app degrades gracefully.
- It adds about $15/month when running 24/7, but it is destroyed with the platform after each session.
