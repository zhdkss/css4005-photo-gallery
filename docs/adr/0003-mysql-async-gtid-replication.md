# ADR-0003: MySQL async GTID replication, manual (scripted) failover

- Status: accepted
- Variant fields: `db_engine = mysql`, `rpo = 1 h`, `rto = 4 h`

## Context
The DB must be self-hosted on VMs: primary + replica in different AZs. RPO 1 h, RTO 4 h.

## Decision
- MySQL 8.0 primary `10.80.20.10` (AZ a) and replica `10.80.21.10` (AZ b), **asynchronous
  binlog replication with GTID auto-positioning**, replication user `repl` with `REQUIRE SSL`.
- Replica is `super_read_only`; it serves `app_ro` (Service `mysql-ro`) and, like the primary, runs the hourly dump timer.
- The app reaches the DB through a selector-less Kubernetes Service `mysql` whose
  EndpointSlice points at the primary. **Failover** (`scripts/drills/db-failover.sh`):
  stop primary -> `STOP REPLICA; RESET REPLICA ALL; read_only=OFF` -> patch the EndpointSlice -> app ready.
- Backups that meet RPO 1 h even if both VMs are lost: hourly EBS snapshots (DLM) and
  hourly `mysqldump` to S3, both kept 7 days.

## Alternatives considered
- **Semi-synchronous replication**: RPO ≈ 0 but adds commit latency and stalls when the
  replica AZ is slow; not needed for RPO 1 h.
- **Automatic failover (Orchestrator / MySQL InnoDB Cluster / keepalived VIP)**: faster
  RTO but needs 3 nodes and adds split-brain risk; RTO 4 h allows a human-triggered script.
- **DNS (Route 53 private zone)**: costs $0.50/month and TTL caching delays failover;
  the EndpointSlice switch is instant and free.

## Consequences
- (+) Measured failover in seconds/minutes, far below RTO 4 h; data loss bounded by replica lag (seconds).
- (−) After failover the old primary must **not** be started as primary again
  (split brain): it is rebuilt as the new replica.
- (−) Async: transactions committed in the last lag window can be lost.
