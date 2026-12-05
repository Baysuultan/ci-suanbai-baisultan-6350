---
title: "CSS4005 Final Project Report: Campus maps POIs"
subtitle: "Self-hosted cloud platform on AWS · resource prefix ci-suanbai-baisultan-6350"
---

All evidence comes from two builds of the platform on **2026-12-05** (times are UTC). **Session 1**: `terraform apply` at 06:22, load test, alarms, backups and restore, destroyed at about 08:15. **Session 2**: a fresh `apply` at about 08:47 with the replica fix, then the network and VM checks, replication, roles, rollback, logs, self-healing, zone and failover drills, and `destroy` at the end. Screenshots and captured terminal output are in [`docs/evidence/`](https://github.com/Baysuultan/ci-suanbai-baisultan-6350/tree/main/docs/evidence) (full text outputs of session 2 in `docs/evidence/session2/`), and every screenshot shows the prefix `ci-suanbai-baisultan-6350`. Figure numbers match the evidence file numbers. File references point to the repository.

## 0. Cover

| | |
|---|---|
| Student | Suanbay Baysultan, student ID 67692 |
| Course / stream | CSS4005-ENG-1 |
| Track | AWS (own account 384964160619, Free plan with credits) |
| Region / zones | `us-east-1`, zones `us-east-1a`, `us-east-1b` |
| Repository | https://github.com/Baysuultan/ci-suanbai-baisultan-6350 (public) |
| Demo video (if torn down) | __ |
| Submission date | 2026-12-__ |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Campus maps POIs | `APP_NAME` in `k8s/app/configmap.yaml`; items are campus points of interest (e.g. "Main library, entrance A"). Fig. 4, Fig. 5 |
| resource_prefix | ci-suanbai-baisultan-6350 | `name_prefix` in `terraform/terraform.tfvars`, `default_tags.Project`; visible on every resource in Figs. 1, 12–14, 21–23 |
| vpc_cidr | 10.93.0.0/16 | `terraform/modules/network/main.tf`, 6 × /24 subnets (section 3); node IPs 10.93.10.x / 10.93.11.x in Fig. 2 |
| traffic_pattern | spiky | HPA scales up with no stabilization window, ASG target tracking with 1-minute metrics; k6 spike test 0 → 300 VUs (section 5, Figs. 6–12) |
| rpo | 1 h | DLM snapshot every 1 h, `mysqldump` to S3 every hour, async GTID replication (section 7, Fig. 20, evidence `19-db-restore.txt`) |
| rto | 30 min | restore test measured at 1.5 s against 1800 s (section 7) |
| monthly_budget_usd | 40 | AWS Budget `ci-suanbai-baisultan-6350-monthly-40usd` with alerts at 50/80/100 % and a forecast alert (`terraform/bootstrap/main.tf`). Fig. 22 |
| db_engine | mysql | MySQL 8 on EC2: primary `10.93.20.10` (1a), replica `10.93.21.10` (1b). Fig. 1 outputs |
| clickhouse_required | yes | ClickHouse VM `10.93.20.20`, app writes events. Fig. 20 |
| cluster | k3s-on-autoscaled-vms | k3s server + agent ASG min 2 / max 4 over two zones (`terraform/modules/cluster/main.tf`). Figs. 2, 12 |
| hpa_cpu_target | 70 | `k8s/app/hpa.yaml` `averageUtilization: 70`. Figs. 4, 7, 9 (`cpu: x%/70%`) |
| password_min_length | 14 | MySQL `validate_password.length=14`, app `PASSWORD_MIN_LENGTH=14`, CI test `tests/test_variant.py`; `/info` shows `min_length: 14` (Fig. 4) |
| password_require_symbol | no | `validate_password.special_char_count=0`, `PASSWORD_REQUIRE_SYMBOL=false`, `random_password special=false`; `/info` shows `require_symbol: false` |
| alert_cpu_pct | 70 | alarm `ci-suanbai-baisultan-6350-agents-cpu-above-70` (`terraform/modules/monitoring/main.tf:17`). Figs. 13, 14 |
| alert_5xx_per_min | 20 | alarm `ci-suanbai-baisultan-6350-5xx-above-20-per-min` (`monitoring/main.tf:34`). Figs. 15, 16 |
| backup_retention_days | 30 | DLM `retain_rule` 30 days (`terraform/modules/database/main.tf:163`); S3 lifecycle expires `backups/` after 30 days (`terraform/modules/storage/main.tf:55`) |

## 2. Architecture

### 2.1 Diagram

![Fig. 0. Architecture as built. Source: docs/evidence/00-architecture.mmd](evidence/00-architecture.png)

Users reach only the ALB, which sits in both public subnets. The ALB forwards to the Traefik NodePort 30080 on the k3s agents in the app subnets of both zones. Pods talk to MySQL (3306) and ClickHouse (8123) in the db subnets and to S3 through a gateway endpoint. Everything else goes out through one NAT gateway. CI pushes images to ECR and deploys through an SSM port-forward to the k3s API, with no inbound port opened for it.

### 2.2 Shared responsibility

AWS is responsible for the physical data centres, the hypervisor, the network fabric, the durability of EBS, S3 and SSM, and the managed services I use (ALB, NAT gateway, CloudWatch, SNS, ECR, DLM). I am responsible for everything inside the VMs: the Ubuntu OS and its patching, k3s, MySQL and ClickHouse (installation, configuration, users, replication, backups, restore, failover, upgrades), plus security groups, NACLs, IAM policies, secret handling, TLS settings and cost. Self-hosting the database moves the most work to me. RDS would take over backups, point-in-time restore, Multi-AZ failover, patching and monitoring, and here I had to build each of those; replication even failed in the first build because of my own startup-script bug (section 7).

### 2.3 Architecture Decision Records (≥ 4)

Seven ADRs are in [`docs/adr/`](https://github.com/Baysuultan/ci-suanbai-baisultan-6350/tree/main/docs/adr), each with Context → Decision → Alternatives → Consequences. Summary:

| ADR | Decision | Main alternative | Trade-off accepted |
|---|---|---|---|
| 0001 | One NAT gateway in 1a | One NAT per zone | saves about $33/month; if 1a fails, private subnets in 1b lose internet egress (S3 still works through the gateway endpoint) |
| 0002 | k3s on an ASG, ALB → Traefik NodePort | EKS; NLB; ingress-nginx | no EKS control-plane fee ($73/month); the server node is a single point for the API (running pods keep serving) |
| 0003 | MySQL async GTID replication, scripted manual failover | semi-sync; InnoDB Cluster; RDS | simple and fits t3.micro; failover loses up to the replica lag and needs an operator |
| 0004 | Self-signed certificate imported into ACM | ACM public cert with a domain | no domain cost; browsers show a warning |
| 0005 | ClickHouse on its own VM | inside the cluster; on the MySQL VM | isolates memory-hungry analytics; one more VM |
| 0006 | SSM Parameter Store SecureString | Secrets Manager | free; no built-in rotation, so rotation is a script |
| 0007 | Persistent bootstrap stack + ephemeral platform | one stack kept 24/7 | keeps the bill far under $40; every session starts with a 5-minute apply |

## 3. Networking

| Tier | Zone | CIDR | Route table / route |
|---|---|---|---|
| public | 1a / 1b | 10.93.0.0/24 / 10.93.1.0/24 | `…-rt-public`: 0.0.0.0/0 → IGW |
| app | 1a / 1b | 10.93.10.0/24 / 10.93.11.0/24 | `…-rt-private`: 0.0.0.0/0 → NAT (1a); S3 prefix list → gateway endpoint |
| db | 1a / 1b | 10.93.20.0/24 / 10.93.21.0/24 | `…-rt-private` (same as app) |

Security groups are chained by reference, not by CIDR:

| SG | Port | Source | Why |
|---|---|---|---|
| alb-sg | 80, 443 | 0.0.0.0/0 | the only public entry; 80 redirects to 443 |
| node-sg | 30080 | alb-sg | ALB → Traefik NodePort |
| node-sg | 6443, 10250, 8472/udp, 9100 | node-sg | k3s API, kubelet, flannel VXLAN, node-exporter |
| mysql-sg | 3306 | node-sg | app pods (SNAT to node IP) → MySQL |
| mysql-sg | 3306 | mysql-sg | replication primary ↔ replica |
| clickhouse-sg | 8123 | node-sg | app → ClickHouse HTTP |

**Second layer.** A stateless NACL on the db subnets allows 3306 from the app /23 and db /23, and 8123 from the app /23. It explicitly denies 3306, 8123 and 9000–9009 from 0.0.0.0/0 before the ephemeral-port allow rule, and denies everything else implicitly. So even a wrong security-group rule cannot expose the database.

**DB unreachable** (`scripts/drills/db-unreachable.sh`, session 2, Fig. 26). (1) From the internet: the MySQL and ClickHouse VMs have no public IP, and `nc -zv` to port 3306 on the ALB (the only public endpoint) times out on both ALB addresses. (2) From the public tier: the script launched a temporary VM in `public-a` (`10.93.0.178`, its own security group with egress only); `nc -zv` to `10.93.20.10:3306`, `10.93.21.10:3306` and `10.93.20.20:8123` all timed out, because the db security groups only accept node-sg and the db NACL denies these ports from everything except the app and db /23. (3) For contrast, from the app tier (k3s server `10.93.10.10`) the connection to `10.93.20.10:3306` succeeded. The temporary VM and its security group were removed by the script.

```text
| ci-suanbai-baisultan-6350-mysql-replica |  10.93.21.10 |  none  |
| ci-suanbai-baisultan-6350-clickhouse    |  10.93.20.20 |  none  |
| ci-suanbai-baisultan-6350-mysql-primary |  10.93.20.10 |  none  |
nc: connect to ci-suanbai-baisultan-6350-alb-….elb.amazonaws.com port 3306 (tcp) timed out
probe IP: 10.93.0.178
nc: connect to 10.93.20.10 port 3306 (tcp) timed out   -> NOT reachable from the public tier
nc: connect to 10.93.21.10 port 3306 (tcp) timed out   -> NOT reachable from the public tier
nc: connect to 10.93.20.20 port 8123 (tcp) timed out   -> NOT reachable from the public tier
app-tier IP: 10.93.10.10
Connection to 10.93.20.10 3306 port [tcp/mysql] succeeded!
```

![Fig. 26. DB tier unreachable from the internet and from the public subnet, reachable from the app tier.](evidence/26-db-unreachable.png)

## 4. Compute, Linux and the Kubernetes cluster

- **Launch templates and startup scripts.** `terraform/templates/common.sh.tftpl` (unattended-upgrades, AWS CLI, CloudWatch agent, SSH disabled), `terraform/modules/cluster/templates/k3s-{common,server,agent}.sh.tftpl`, `terraform/modules/database/templates/{mysql,clickhouse}.sh.tftpl`. Secrets are read from SSM at boot; user data contains only parameter names.
- **Hardening.** MySQL runs as `mysql`, ClickHouse as `clickhouse`, the backup timer as `mysqlbackup` (socket auth, no password). IMDSv2 is required on every instance. There is no SSH key and no port 22 in any security group; operators and CI use SSM Session Manager (Fig. 2 shows `kube-tunnel.sh` opening an SSM port-forward to `i-091cc9b1bd5ebbc70:6443`). Ubuntu 24.04.5 LTS on all nodes. Checked on the running VMs with `scripts/drills/vm-checks.sh` (session 2, Figs. 27, 27b):

| VM | Listening (ss -tulpn) | Service user | SSH | Auto updates | IMDSv1 |
|---|---|---|---|---|---|
| mysql-primary | 3306 on 127.0.0.1 and 10.93.20.10, 33060 on localhost | `mysql` | inactive, disabled | unattended-upgrades active | HTTP 401 |
| clickhouse | 8123, 9000–9009 on 10.93.20.20 and localhost | `clickhouse` | inactive, disabled | active | HTTP 401 |
| k3s-server | 6443, 10250 (k3s API, kubelet), the rest on localhost | `root` (k3s needs root to manage containers and networking) | inactive, disabled | active | HTTP 401 |

![Fig. 27. VM checks: listening ports, service users, SSH off, unattended-upgrades, IMDSv2 only.](evidence/27-vm-checks.png)

![Fig. 27b. VM checks (continued): ClickHouse and the k3s server.](evidence/27b-vm-checks.png)
- **Cluster.** One k3s server (`10.93.10.10`, control-plane, us-east-1a) and an agent ASG over both zones. Kubernetes v1.37.3+k3s1, containerd 2.3.7.

![Fig. 2. `kubectl get nodes -L topology.kubernetes.io/zone`: server in 1a, agents in 1a and 1b, all Ready.](evidence/02-k3s-nodes-zones.png)

- **Workload** (`k8s/app/`). Deployment with min 2 replicas, `RollingUpdate` with `maxUnavailable: 0, maxSurge: 1`; requests 100m CPU / 160Mi, limits 500m / 320Mi; liveness `/healthz` and readiness `/readyz`; `runAsNonRoot` (UID 10001), read-only root filesystem, all capabilities dropped, no privilege escalation; `topologySpreadConstraints` on zone and hostname (maxSkew 1); a PodDisruptionBudget; Service + Ingress (Traefik); ConfigMap for non-secret settings. The Secret `campus-secrets` is created from SSM by the k3s server at boot and refreshed by CI at each deploy; it is mounted as files (mode 0440, group 10001).
- **HPA at 70 %.** Fig. 4 shows the two pods spread over 1a and 1b and `cpu: 4%/70%, min 2, max 8`; Figs. 28 and 43 show the same after the session 2 rebuild.

![Fig. 28. Session 2: pods in both zones, HPA, /info.](evidence/28-pods-hpa-session2.png)

![Fig. 43. `kubectl get nodes` with zones, `get pods -o wide` and HPA, as shown in the demo.](evidence/43-video-kubectl.png)

![Fig. 4. Pods in both zones, HPA at 70 %, and `/info` showing the owner, MySQL, S3, analytics and the password policy.](evidence/04-app-pods-hpa-info.png)

- **Rolling update and rollback.** CI run #13 (Fig. 3) deployed image `0daa6dd` with `kubectl apply -k` and `rollout status`; the app reports `version 1.0.13, git_sha 0daa6dd` (Fig. 4). In session 2 the push run #24 deployed `9188fc6` (`version 1.0.24`, Fig. 45). I then rolled out a configuration change (`kubectl set env … RELEASE_NOTE=v2-demo`) with zero-downtime `RollingUpdate`, giving revisions 1 and 2 (Fig. 33), and ran the **rollback** workflow from GitHub Actions (`rollback #1`, green, Fig. 34). It runs `kubectl rollout undo` and waits for readiness; afterwards the history shows revisions 2 and 3, where 3 is the restored revision 1 (Fig. 35).

![Fig. 33. `kubectl rollout history` after the new revision.](evidence/33-rollout-history.png)

![Fig. 34. The rollback workflow run in GitHub Actions.](evidence/34-rollback-workflow.png)

![Fig. 35. History after the rollback: revision 1 became revision 3.](evidence/35-rollout-after-rollback.png)
- **Node and zone drill** (`scripts/drills/zone-drill.sh us-east-1b`, Fig. 39). With a probe sending requests to the site through the ALB, I cordoned and drained the only agent in us-east-1b (`ip-10-93-11-12`). The app pod and Traefik on it were evicted (the PDB keeps at least one pod available) and rescheduled on the 1a agent, so both app pods ran in 1a. **User impact: 0 failed of 48 requests, longest outage 0 s.** The node was uncordoned afterwards. The abrupt node loss (VM terminated) is the self-healing drill in section 5.

![Fig. 39. Zone drill: us-east-1b drained, pods moved to 1a, 0 failed requests.](evidence/39-zone-drill.png)

## 5. Load balancing and auto scaling

- **ALB** `ci-suanbai-baisultan-6350-alb` in both public subnets. HTTP:80 returns 301 to HTTPS:443 (TLS 1.2/1.3 policy). Target group `ci-suanbai-baisultan-6350-tg` on port 30080 with health check `/readyz`; the targets are the ASG agents. The unhealthy-targets alarm watches it (Fig. 17).
- **Pod scaling** (`k8s/app/hpa.yaml`): 70 % CPU, min 2, max 8; scale-up with no stabilization, up to +100 % or +4 pods per 15 s; scale-down after a 300 s window, 1 pod per minute.
- **Node scaling** (`terraform/modules/cluster/main.tf:110–154`): ASG min 2, max 4, target tracking on average CPU 60 % with 1-minute detailed monitoring.
- **Why this fits spiky traffic.** Spikes need capacity within a minute, so scale-out is immediate and aggressive at both levels. Spikes also end suddenly and may come back, so scale-in is slow to avoid flapping and repeated cold starts.

**Load test.** k6 (`scripts/k6/spike.js`): 6 stages, up to 300 VUs, 15 min 30 s, against the ALB.

| Metric | Result |
|---|---|
| Requests | 207,961 (223 req/s average) |
| Latency | avg 301.65 ms, median 232.78 ms, p90 430.62 ms, **p95 594.73 ms** (threshold < 1500 ms ✓) |
| Failed requests | **0.01 %** (25 of 207,961, threshold < 2 % ✓) |
| Pods | HPA 2 → 3 → 7 → 8 within about 30 s of CPU reaching 359 %/70 %, held at 8, then back to 3 |
| Nodes | ASG desired 2 → 4 (one new agent per zone: `ip-10-93-10-117` in 1a, `ip-10-93-11-51` in 1b), then back to 2 |

The HPA reports CPU as a percentage of the 100m request, so 400 % means about 400m per pod, close to the 500m limit. The 25 failed requests were 5xx during the first seconds of the spike, before new pods became ready.

![Fig. 6. k6 spike test running against the ALB.](evidence/06-k6-running.png)

![Fig. 7. HPA scale-out from 2 to 8 replicas.](evidence/07-hpa-scaleout-2-to-8.png)

![Fig. 8. Nodes during the load.](evidence/08-nodes-during-load.png)

![Fig. 9. The full HPA cycle: idle 4 %, spike to about 400 %, 8 replicas, load gone.](evidence/09-hpa-full-cycle.png)

![Fig. 10. k6 summary: thresholds passed, p95 594.73 ms, 0.01 % failed.](evidence/10-k6-summary.png)

![Fig. 11. HPA scale-in after the test.](evidence/11-hpa-scale-in.png)

![Fig. 12. ASG adds two agents (one per zone); they go from NotReady to Ready in seconds.](evidence/12-asg-new-nodes.png)

The CloudWatch dashboard (Fig. 21) shows the same test as graphs: ALB requests peak at about 37.9k per minute, p95 latency briefly above 1 s at the very start, agent CPU up to 93 %, and ASG desired/in-service capacity 2 → 4 → 2.

- **Self-healing** (`scripts/drills/self-healing.sh`, Figs. 37, 38). Step 1: I deleted an app pod; the Deployment created a new one, Ready in about 12 s. Step 2: I terminated an agent VM through the ASG without lowering the desired capacity. The ASG launched a replacement in the same zone at 09:20:24 (Fig. 38), and the new agent `ip-10-93-10-153` joined the cluster and was **Ready 88 s** after the termination; the dead node object was then deleted. **Finding:** the probe through the ALB saw **17 failed of 93 requests (18 %), longest outage 6.3 s** (502s and 3-second timeouts) while the terminated VM went down. The cause is that the VM disappeared abruptly: the ALB kept it as a healthy target until its health checks failed (2 × interval), and Traefik still had endpoints for the pod on it. The zone drill above, where the node is *drained* first, had 0 failures, which confirms this. Mitigation: an ASG termination lifecycle hook that cordons and drains the node (so the PDB and `preStop` take effect) before the VM is shut down, a shorter ALB health-check interval and deregistration delay, and at least 3 replicas so one node loss removes a smaller share of capacity.

![Fig. 37. Self-healing drill: pod recreated, agent replaced and Ready in 88 s, user impact measured.](evidence/37-self-healing.png)

![Fig. 38. ASG activity: the terminated agent and its replacement.](evidence/38-asg-activity-replace.png)
- **HTTPS.** No domain is owned, so a self-signed certificate for the ALB DNS name is generated by Terraform and imported into ACM (ADR 0004). Terraform outputs `app_url = https://…elb.amazonaws.com` (Fig. 1); the browser marks the page "Not secure" because the certificate is self-signed (Fig. 5).

![Fig. 5. The app through the ALB: theme, owner and the pod that served the request.](evidence/05-app-browser.png)

![Fig. 44. Session 2: the site through the ALB (version 1.0.24).](evidence/44-site.png)

![Fig. 45. Session 2: `/info` with owner, MySQL, S3, analytics and the password policy 14 / no symbol.](evidence/45-info.png)

## 6. Storage

- **Bucket** `ci-suanbai-baisultan-6350-files` (`terraform/modules/storage/main.tf`): versioning enabled; SSE-S3; Block Public Access on all four settings; object ownership enforced; bucket policy denies non-TLS requests. Lifecycle JSON (as Terraform renders it):

```json
{"Rules": [
  {"ID": "items-to-ia", "Filter": {"Prefix": "items/"}, "Status": "Enabled",
   "Transitions": [{"Days": 30, "StorageClass": "STANDARD_IA"}],
   "NoncurrentVersionExpiration": {"NoncurrentDays": 7}},
  {"ID": "backups-retention-30d", "Filter": {"Prefix": "backups/"}, "Status": "Enabled",
   "Expiration": {"Days": 30}, "NoncurrentVersionExpiration": {"NoncurrentDays": 1}},
  {"ID": "abort-incomplete-uploads", "Filter": {}, "Status": "Enabled",
   "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 7}}]}
```

- **Presigned URL working and expiring** (evidence `18-presigned-url.txt`, 07:20):

```text
POST /api/items/1/attachment                -> attachment_name README.md
GET  /api/items/1/attachment/url?ttl=30     -> S3 presigned URL, X-Amz-Expires=30
fetch immediately                           -> 200
fetch after 35 s                            -> 403 AccessDenied "Request has expired"
                                               (Expires 07:21:10Z, ServerTime 07:21:16Z)
```

- **DB data disk.** MySQL data lives on a separate encrypted gp3 volume mounted at `/var/lib/mysql`, not on the root disk (dashboard panel "Disk used % (/var/lib/mysql, /)" in Fig. 21). DLM policy "every-1h-keep-30d" snapshots volumes tagged for backup every hour and keeps them 30 days. Fig. 20 shows two completed 10 GiB snapshots taken at 07:14.

## 7. Self-hosted database

- **Engine and placement.** MySQL 8 from the Ubuntu 24.04 packages on t3.micro: primary `10.93.20.10` in us-east-1a, replica `10.93.21.10` in us-east-1b (Fig. 1), each with its own encrypted data volume. Replication is designed as asynchronous binlog replication with GTID auto-positioning over TLS, by a `repl` user allowed only from the db subnets (ADR 0003).
- **Replication.** Session 1 found a bug: the replica's startup script wrote `super_read_only = ON` into the MySQL config *before* `apt install mysql-server`. The package's post-install step starts a temporary `mysqld` to initialise system tables, which cannot write under `super_read_only`, so it hung, and `mysql.service` never started (Fig. 20 and the red replica-lag alarm in Fig. 21). I fixed the order (read-only settings are written after the install, then MySQL is restarted; pull request 4) and rebuilt both MySQL VMs in session 2. Result (`scripts/drills/db-checks.sh`, session 2):

```text
                  Source_Host: 10.93.20.10
           Replica_IO_Running: Yes
          Replica_SQL_Running: Yes
        Seconds_Behind_Source: 0
                Auto_Position: 1
read_only=1 super_read_only=1
items on replica: 100
items on primary: 100
```

Replication uses GTID auto-positioning, the replica is read-only, lag is 0, and the row counts match.
- **ClickHouse.** The app sends an event for each `create`, `update`, `delete`, `attach` and `presign` to `campus.events` over HTTP 8123 (`CLICKHOUSE_URL` from SSM). After the load test: `create 10061, attach 1, presign 1` (Fig. 20).

![Fig. 20. DLM snapshots completed; ClickHouse event counts; the replica check failing (MySQL not running on the replica).](evidence/20-snapshots-clickhouse-dbchecks-fail.png)

- **Roles.** `admin@localhost` (socket auth, owner); `app_rw` (SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, INDEX, REFERENCES on `campus.*`, max 60 connections) and `app_ro` (SELECT on `campus.*`, max 10 connections), both limited to host `10.93.10.0/255.255.254.0` (the app /23); `repl` (REPLICATION SLAVE, db /23, `REQUIRE SSL`); `mysqlbackup` (SELECT, SHOW VIEW, TRIGGER, EVENT, LOCK TABLES, PROCESS, REPLICATION CLIENT, socket auth). Grants are in `terraform/modules/database/templates/mysql.sh.tftpl:70–81`. Denied actions, run from a pod in the cluster with the real credentials (session 2, `docs/evidence/session2/db-checks-1.txt`):

| Role | Action | Result |
|---|---|---|
| `app_rw` | `DROP TABLE items` | ERROR 1142, command denied |
| `app_rw` | `SELECT * FROM mysql.user` | ERROR 1142, command denied |
| `app_ro` | `INSERT INTO items …` | ERROR 1142, command denied |
| `app_ro` | `SELECT COUNT(*) FROM items` | allowed (50 rows at that moment) |
- **Password policy.** `validate_password` component with `length = 14`, `policy = MEDIUM`, `mixed_case_count = 1`, `number_count = 1`, `special_char_count = 0` (`terraform/modules/database/templates/mysql.sh.tftpl:46–50`). The app uses the same rule (`PASSWORD_MIN_LENGTH=14`, `PASSWORD_REQUIRE_SYMBOL=false`, `/info` in Fig. 45), and `tests/test_variant.py` runs in CI. Session 2 results:

```text
validate_password.length              14
validate_password.special_char_count  0
weak password 'Short1abc' (9 chars)   -> ERROR 1819 (HY000): Your password does not satisfy the current policy requirements
'CampusMapsPoi2026x' (18, no symbol)  -> accepted
POST /api/admin/check-password
  Short1abc           -> ok:false (too short)
  campusmapspoi2026   -> ok:false (no upper-case letter)
  CampusMapsPoi2026x  -> ok:true  (no symbol needed)
```
- **Backups and RPO.** Two independent hourly copies: DLM EBS snapshots every 1 h (Fig. 20) and a `mysqldump --single-transaction` systemd timer every hour uploading to `s3://ci-suanbai-baisultan-6350-files/backups/mysql/` (dumps at 06:30 and 07:24 in this session). Both keep 30 days. In the worst case the last hour of writes is lost, which meets RPO = 1 h. With working replication, a primary failure would lose only the replica lag (seconds).
- **Restore test** (`scripts/drills/db-restore-test.sh`, evidence `19-db-restore.txt`, 07:24). Steps: take a fresh dump to S3, download it, restore into a scratch database `campus_restore`, compare row counts.

```text
uploaded s3://ci-suanbai-baisultan-6350-files/backups/mysql/campus-20261205T072401Z.sql.gz
live items 20700 / restored items 20700
restore time 1.5 s (RTO target 1800 s)
```

The data matched exactly, and the restore took 1.5 s against an RTO of 30 min. A full rebuild of a lost DB VM (Terraform replaces the instance, about 3–5 minutes, then restore the latest dump) also stays within 30 minutes.

- **Failover drill** (`scripts/drills/db-failover.sh`, session 2, Fig. 40). Before: 100 items, primary GTID `…:1-115`, replica `Yes/Yes`, lag 0, same executed GTID set. Steps: (1) stop MySQL on the primary (simulated failure); (2) promote the replica (`STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only=OFF, read_only=OFF`); (3) switch `DB_URL` in the ConfigMap to `10.93.21.10` and restart the pods; (4) wait until `/readyz` returns 200.

```text
promotion took        : 23 s
total time to recover : 39 s   (RTO target 30 min = 1800 s)
items before / after  : 100 / 100 (data loss: 0 items; RPO target 1 h)
probe on /readyz      : requests=53 failed=36 (67.92%) longest_outage=28.2s
```

Recovery took 39 s against an RTO of 1800 s, and no data was lost against an RPO of 1 h. Users saw about 28 s of 503 from `/readyz`, from the moment the primary stopped until the restarted pods connected to the new primary. Failover is manual here (an operator runs the script); automatic detection would need an orchestrator (ADR 0003).

![Fig. 40. DB failover drill: promotion 23 s, recovery 39 s, 0 rows lost.](evidence/40-db-failover.png)
- **Self-hosted vs managed:**

| | Self-hosted MySQL on EC2 (this project) | Amazon RDS for MySQL Multi-AZ |
|---|---|---|
| Backups | built by me: DLM + mysqldump timer + lifecycle | automatic, point-in-time restore to the second |
| Patching | unattended-upgrades for the OS; MySQL upgrades by hand | managed maintenance windows |
| Failover | scripted and manual; my replica bootstrap failed | automatic, about 60–120 s, synchronous standby |
| Monitoring | CloudWatch agent + custom replica-lag metric | Enhanced Monitoring and Performance Insights included |
| Cost (2 × t3.micro + 2 × 10 GiB gp3) | about $17/month | db.t3.micro Multi-AZ about $30/month + storage |
| Effort | high: cnf, users, TLS, replication, backup scripts, drills | low |

Conclusion: self-hosting is cheaper and taught me what a managed database does, but every feature became my responsibility, and the replica failure shows the risk. For a real campus app with a small team I would choose RDS Multi-AZ; self-hosting only makes sense when the engine or configuration is not offered as a managed service or cost is critical.

## 8. Identity and secrets

| Role | Can access |
|---|---|
| `…-k3s-agent-role` | ECR pull on the one repository, S3 `items/*`, its log groups, read the k3s join token parameter |
| `…-k3s-server-role` | as agent, plus read `/ci-suanbai-baisultan-6350/app/*` and write the kubeconfig parameter |
| `…-mysql-role` | read `db/*` parameters, S3 `backups/*`, its log groups |
| `…-clickhouse-role` | read `clickhouse/*` parameters, its log groups |
| `…-github-deploy` | assumed only through GitHub OIDC with subject limited to `main` of this repository; ECR push, SSM port-forward to the k3s server only, read `app/*` and the kubeconfig |
| `…-dlm-role` | create and delete snapshots for the DLM policy |

All instance roles also have `AmazonSSMManagedInstanceCore` for Session Manager. Known gap: pods share their node's role, because k3s has no IRSA. In production I would use EKS Pod Identity or the AWS STS web identity with a projected service-account token.

- **Secrets** live in SSM Parameter Store as SecureString under `/ci-suanbai-baisultan-6350/` (Fig. 1 output `ssm_parameter_path`): MySQL admin, `app_rw`, `app_ro` and `repl` passwords, the app `SECRET_KEY`, the ClickHouse URL, the k3s token and the kubeconfig. Terraform generates them with `random_password` (length ≥ 14, no symbols). VMs fetch them at boot with their role and write files with mode 0400; the k3s server and CI create the Kubernetes Secret; pods read files from `/run/secrets/campus/` (mode 0440, group 10001).
- **No secret in git, images, user data or outputs.** gitleaks scans the full git history in CI: "No leaks detected" (Fig. 3). User data contains only parameter names. Terraform outputs only IDs, IPs and names (Fig. 1). The image contains only the app code. The state bucket is private, versioned and encrypted.
- **Rotation plan** for `app_rw`: (1) generate a new 14+ character password and write it to SSM as a new version; (2) `ALTER USER 'app_rw'@'10.93.10.0/255.255.254.0' IDENTIFIED BY '…' RETAIN CURRENT PASSWORD` (MySQL dual passwords, so old and new both work); (3) rerun the deploy workflow, which recreates `campus-secrets`, and wait for the rollout; (4) `ALTER USER … DISCARD OLD PASSWORD`. No downtime. Rotation was not performed in this session.

## 9. Containers and CI/CD

- **Image** (`Dockerfile`): multi-stage build on `python:3.12-slim`; dependencies in a venv in the build stage; runtime stage has only the venv and the app, runs `apt-get upgrade` for Debian fixes, runs as non-root UID 10001, has a `HEALTHCHECK` on `/healthz`, and bakes in `APP_VERSION` and `GIT_SHA`. Registry: ECR `ci-suanbai-baisultan-6350/campus-app` with **immutable tags** (the git SHA, e.g. `0daa6dd`), scan on push and a lifecycle policy keeping 15 images.
- **Pipeline** (`.github/workflows/ci.yml`): `lint-test` (ruff, pytest incl. variant tests) and `secret-scan` (gitleaks) → `iac` (terraform fmt/validate, Trivy config, kubeconform) → `image` (docker build, Trivy image failing on CRITICAL, push to ECR) → `deploy` (`kubectl apply -k`, `rollout status`, automatic `rollout undo` if the rollout is not Ready). Run #13 on `main` at `0daa6dd` was green in 2 min 16 s (Fig. 3). **A run blocked by a check** (Fig. 41): a test pull request changed `password_min_length` in `terraform/terraform.tfvars` from 14 to 8. The `lint-test` job failed with 3 failed and 22 passed tests (`test_variant_values_in_tfvars: assert 8 == 14`, the policy test for `Short1Abc`, and the check that the k8s ConfigMap matches Terraform), so `image` and `deploy` were skipped and nothing reached the cluster. The pull request was closed without merging.

![Fig. 41. CI blocked: the variant password-policy tests fail, image and deploy are skipped.](evidence/41-ci-blocked.png)

![Fig. 3. CI run #13: lint-test, secret-scan, iac, image and deploy all green; no leaks detected.](evidence/03-ci-pipeline-deploy-green.png)

- **Deploy and rollback.** Deploy is gated by readiness: `rollout status` waits until the new pods pass `/readyz`, and with `maxUnavailable: 0` the old pods keep serving until then. On failure the job runs `kubectl rollout undo`. Manual rollback is the `rollback.yml` workflow (`rollout undo --to-revision`).
- **CI authentication.** GitHub OIDC to the IAM role `…-github-deploy`, so no long-lived AWS keys exist anywhere. The trust policy checks the audience `sts.amazonaws.com` and the subject. GitHub now sends a subject with numeric IDs (`repo:Baysuultan@198302190/ci-suanbai-baisultan-6350@1483731505:ref:refs/heads/main`), so the trust condition had to match that format (fixed during the session). The k3s API is reached through an SSM port-forward, so 6443 is never open to the internet.

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | gitleaks (full history, CI) | no leaks | — | passed (Fig. 3) |
| Image scan | Trivy image (CI, fails on CRITICAL) + ECR scan on push | no unfixed CRITICAL; base-image OS fixes applied with `apt-get upgrade` | — | passed (image job green, Fig. 3) |
| IaC scan | Trivy config | ALB SG ingress 0.0.0.0/0 (AVD-AWS-0107) | CRITICAL | accepted: a public website needs 80/443; it is the only public ingress |
| IaC scan | Trivy config | SG egress 0.0.0.0/0 (AVD-AWS-0104) | CRITICAL | accepted: updates, SSM and ECR need egress through the NAT; inbound is restricted |
| IaC scan | Trivy config | S3/ECR without a customer-managed KMS key | HIGH / LOW | accepted: SSE-S3 / AES-256 encrypts at rest; a CMK costs $1/month |
| IaC scan | Trivy config | ALB is internet-facing | HIGH | accepted: by design |
| IaC scan | Trivy config | no VPC flow logs, no S3 access logs | MEDIUM | accepted for cost in a short-lived lab; would enable in production |
| IaC scan | DLM description with `/` rejected by AWS | — | fixed (PR 2): description uses only `[0-9A-Za-z _-]` |
| Password policy | MySQL + app + CI test | 14 chars, no symbol | — | enforced in 3 places; `tests/test_variant.py` passes in CI |
| Network review | manual | only the ALB has 0.0.0.0/0 ingress; DB in private subnets behind SG + NACL | — | OK |
| Storage review | manual | BPA on, SSE everywhere, TLS-only policy, versioning | — | OK |
| IAM review | manual | pods share the node role | MEDIUM | accepted: no IRSA on k3s (section 8) |
| Resilience review | self-healing drill | abrupt agent VM loss gives 6.3 s of 502/timeouts (17 of 93 probe requests) | MEDIUM | open: drain through an ASG termination lifecycle hook, faster ALB health checks (section 5) |
| DB failover | failover drill | manual promotion, about 28 s of 503 on `/readyz` | LOW | accepted: within RTO 30 min; automatic failover would need an orchestrator (ADR 0003) |
| TLS | manual | self-signed certificate | MEDIUM | accepted: no domain (ADR 0004) |

## 11. Infrastructure as Code

```text
terraform/
  bootstrap/          persistent: tfstate bucket, ECR, GitHub OIDC role, SNS topic, $40 budget
  main.tf             wires the modules; terraform.tfvars holds the variant (no secrets)
  modules/
    network/          VPC, 6 subnets, IGW, NAT, route tables, S3 gateway endpoint, db NACL
    security/         alb-sg, node-sg, mysql-sg, clickhouse-sg
    iam/              instance roles and profiles, DLM role
    secrets/          random_password + SSM SecureString parameters
    storage/          S3 files bucket, lifecycle, policy
    database/         MySQL primary/replica, ClickHouse, data volumes, DLM policy
    cluster/          k3s server, launch template, agent ASG + target tracking, ALB, ACM cert
    monitoring/       log groups, 7 alarms, dashboard, saved Logs Insights query
k8s/                  app (kustomize), logging (Fluent Bit), monitoring (kube-prometheus-stack)
```

- **State**: S3 backend `ci-suanbai-baisultan-6350-tfstate`, versioned, encrypted, Block Public Access, locking with `use_lockfile` (ADR 0007).
- **fmt / validate** run in the CI `iac` job (green, Fig. 3).
- **Reproducibility**: from an empty account (only bootstrap) `terraform apply` created **122 resources in 4 min 57 s** (Fig. 1), and `terraform destroy` removed all **122** (Fig. 24). The second rebuild in session 2 took **4 min 22 s** for the same 122 resources (Fig. 25), and its destroy again removed all 122 (Fig. 42). Three problems found on the first real apply were fixed in code and merged before the final run: the DLM description charset, the OIDC subject format, and SSM `RunShellScript` running `sh` instead of `bash`.

![Fig. 1. `terraform apply`: 122 added in 4m57s, with outputs (no secrets).](evidence/01-terraform-apply-platform.png)

![Fig. 25. Session 2 rebuild: 122 resources in 4m22s.](evidence/25-apply-session2.png)

## 12. Monitoring and logging

- **Dashboard** `ci-suanbai-baisultan-6350-platform` (Figs. 21, 47): ALB requests and 5xx per minute, p50/p95 latency, healthy/unhealthy targets, agent CPU with the 70 % line, node memory (CloudWatch agent), ASG desired/in-service, MySQL replica lag, DB tier CPU, disk used % for `/var/lib/mysql` and `/`, and the alarm states. Fig. 47 covers both sessions: the CPU spike above the 70 % alarm line and ASG 2 → 4 → 2 during the load test, the gap while the platform was destroyed, and the session 2 data, where the replica-lag panel now has data (the replica works). Pods are shown with `kubectl` (Figs. 4, 28, 43); app RED metrics and pod restarts are also in the Grafana dashboard `k8s/monitoring/dashboards/campus-platform.json`.

![Fig. 21. CloudWatch dashboard during and after the load test.](evidence/21-cloudwatch-dashboard.png)

![Fig. 47. The dashboard over both sessions: CPU spike above the 70 % alarm line, ASG 2 → 4 → 2, then session 2.](evidence/47-dashboard-session2.png)

- **Alarms** (SNS topic `ci-suanbai-baisultan-6350-alerts` → email), 7 own alarms plus 2 ASG target-tracking alarms (Fig. 13):

| Alarm | Condition |
|---|---|
| `…-agents-cpu-above-70` | ASG average CPUUtilization > **70 %** for 2 of 2 minutes |
| `…-5xx-above-20-per-min` | target 5xx + ALB 5xx > **20** per minute |
| `…-unhealthy-targets` | UnHealthyHostCount ≥ 1 for 2 minutes |
| `…-p95-latency-above-1s` | TargetResponseTime p95 > 1 s for 3 minutes |
| `…-mysql-replica-lag` | replica lag > 300 s (or no data) |
| `…-mysql-primary-disk-above-80`, `…-mysql-replica-disk-above-80` | data disk used > 80 % |

![Fig. 13. CloudWatch alarms list.](evidence/13-cloudwatch-alarms-list.png)

**Firing and resolving.** The CPU alarm went OK → ALARM at 06:52:08 during the spike and ALARM → OK at 06:56:08, both times executing the SNS action (Fig. 14). For the 5xx alarm I scaled the deployment to 0 and sent 200 requests: all 200 returned 503 (Fig. 15), the alarm went OK → ALARM at 07:10:38 with SNS (Fig. 16), and I scaled back to 2. The SNS email for `unhealthy-targets` ALARM → OK at 07:15:13 is in Fig. 17.

![Fig. 14. `agents-cpu-above-70` history: OK → ALARM → OK with SNS actions.](evidence/14-alarm-cpu70-history.png)

![Fig. 15. 5xx drill: deployment scaled to 0, 200 × 503.](evidence/15-5xx-drill-503s.png)

![Fig. 16. `5xx-above-20-per-min` history: OK → ALARM at 07:10:38 with SNS.](evidence/16-alarm-5xx-history.png)

![Fig. 17. Alarm email received from SNS.](evidence/17-alarm-email.png)

- **Logs.** Fluent Bit (DaemonSet, `k8s/logging/fluent-bit.yaml`) ships pod logs to `/ci-suanbai-baisultan-6350/app`; the CloudWatch agent ships MySQL and ClickHouse logs, all with 7-day retention. The app logs JSON with a `request_id` (taken from or returned in the `x-request-id` header, `app/main.py:83`). The saved Logs Insights query `ci-suanbai-baisultan-6350/follow-request-id` (`terraform/modules/monitoring/main.tf:142`) follows one request. In session 2 (`scripts/drills/request-id-query.sh`, Fig. 36) I sent `GET /api/items` with `x-request-id: demo141806`; the response echoed the id, and the query returned the log line: pod `campus-app-7bcc9b7f7c-25pcr`, `GET /api/items`, status 200, 11.2 ms.

![Fig. 36. One request followed by its request_id in CloudWatch Logs Insights.](evidence/36-request-id-query.png)

## 13. High availability, Well-Architected and cost

- **Zone failure.** Every tier except the NAT gateway and the k3s server spans two zones: the ALB, the agents (topology spread keeps pods in both zones, Fig. 4), and MySQL (primary 1a, replica 1b). Drill results (session 2): draining the whole of us-east-1b moved all pods to 1a with **0 failed requests** (Fig. 39); losing an agent VM abruptly caused 6.3 s of errors and the ASG replaced it in 88 s (Fig. 37); losing the primary database was recovered in 39 s with no data loss by promoting the replica in the other zone (Fig. 40). The remaining risks are the single NAT (ADR 0001) and the server in 1a (running pods keep serving, but there is no new scheduling until it is back).
- **Well-Architected review:**
  - *Operational excellence.* Everything is code (122 resources in Terraform, manifests in git), CI deploys with readiness gates and automatic rollback, and drills are scripts in `scripts/drills/`. Evidence: Figs. 1, 3, 24.
  - *Security.* One public entry point, SGs chained by reference plus a NACL, no SSH, IMDSv2, roles instead of keys, OIDC for CI, secrets in SSM, gitleaks and Trivy in CI. Weak point: shared node role for pods. Evidence: section 3, Fig. 3.
  - *Reliability.* Two zones, HPA and ASG, PDB and topology spread, hourly backups with a timed restore (1.5 s, 20,700 rows match). Weak point: the replica failed in this build and the single NAT. Evidence: Figs. 9, 12, 20.
  - *Performance efficiency.* HPA reacted to the spike within about 30 s and the ASG within a few minutes; p95 stayed at 595 ms under 300 VUs. Evidence: Figs. 7, 10, 12.
  - *Cost optimization.* Free-tier-eligible instance types, one NAT, S3 gateway endpoint, and the platform only exists while in use. Evidence: Fig. 22, below.
  - *Sustainability.* Scale-in returns to 2 pods and 2 nodes after load, and the whole platform is destroyed between sessions, so no idle VMs run.
- **Cost.**

| | Amount |
|---|---|
| 24/7 estimate (AWS Pricing Calculator, us-east-1) | about **$150/month** (≈ $0.21/h): NAT ≈ $33, ALB ≈ $22, 3 × t3.small k3s ≈ $45, ClickHouse ≈ $15, 2 × t3.micro MySQL ≈ $15, public IPv4 ≈ $11, EBS ≈ $8 |
| Actual model | platform runs only during work sessions: about 2 h + 1.2 h on 2026-12-05 ≈ $0.70, plus a few cents for the bootstrap stack (S3 state, ECR) |
| Budget | `ci-suanbai-baisultan-6350-monthly-40usd`, $40, alerts at 50/80/100 % and forecast; status **OK**; after both sessions the budget shows $0.00 actual spend, because the usage is covered by AWS credits (Figs. 22, 48) |

The 24/7 estimate is above the $40 cap, so the design keeps the platform ephemeral (ADR 0007). Optimizations: (1) one NAT gateway instead of two, −$33/month; (2) S3 gateway endpoint, so backups and images do not pay NAT data processing; (3) t3.micro/t3.small instances; (4) destroy between sessions; (5) 7-day log retention, S3 lifecycle to STANDARD_IA and backup expiry at 30 days, ECR lifecycle keeping 15 images.

![Fig. 22. AWS Budget $40, status OK.](evidence/22-budget-40usd.png)

![Fig. 48. Budget after session 2: $40, healthy, $0.00 used.](evidence/48-budget.png)

![Fig. 23. EC2 instances (no public IPs); the terminated instance is an agent removed by ASG scale-in.](evidence/23-ec2-instances.png)

- **Teardown proof.** Session 1: `terraform destroy` at about 08:15 UTC, "Destroy complete! Resources: 122 destroyed." (Fig. 24). Session 2: "Destroy complete! Resources: 122 destroyed." (Fig. 42). The bootstrap stack (state bucket, ECR, OIDC role, SNS, budget) is kept on purpose; it has no running compute.

![Fig. 24. `terraform destroy`, session 1: 122 destroyed.](evidence/24-terraform-destroy.png)

![Fig. 42. `terraform destroy`, session 2: 122 destroyed.](evidence/42-destroy-session2.png)

## 14. Reflection

- **Hardest problem.** The MySQL replica. The replica's startup script set `super_read_only` before the package was installed, and the package's post-install step hung trying to write system tables, so MySQL never started. It was hard to find because the VM itself looked healthy and SSM commands just timed out; the clue was the apt process still running and `mysql.service` disabled. I fixed the order in the startup script (pull request 4), rebuilt the platform, and in session 2 replication worked (lag 0) and the failover drill passed. Other real problems solved during the build: AWS DLM rejects `/` in descriptions, GitHub's OIDC subject now contains numeric owner and repository IDs, SSM `AWS-RunShellScript` runs `sh` so bash-only syntax failed, and a repeated CI run on the same commit failed because ECR tags are immutable (fixed by reusing the existing image, pull request 7).
- **What I would do differently.** Build and test the database pair on its own first before running the whole platform; add a startup check that fails loudly if `mysqld` is not running; add an ASG termination lifecycle hook that drains a node before its VM stops (the self-healing drill showed 6.3 s of errors without it); use a real domain with an ACM certificate; and for production use RDS Multi-AZ, two NAT gateways and per-pod IAM.
- **Sources and tools.** Course template `weeebdev-edu/css4005-final-project` and the course PDFs (assignment, rubric, free-tier guide); k3s documentation (installation, agent join); AWS documentation for VPC, ALB, ASG target tracking, DLM, SSM Session Manager, CloudWatch agent and IAM OIDC for GitHub Actions; MySQL 8 reference manual (GTID replication, `validate_password`, dual passwords); Kubernetes HPA v2 documentation; Grafana k6 docs; Trivy and gitleaks docs. Tools: Terraform, AWS CLI with the Session Manager plugin, kubectl, k6, Docker, GitHub Actions, WSL on Windows 11. An AI assistant was used to help draft Terraform modules, scripts and parts of this report text and to debug errors; I ran every command myself, checked the results in AWS, and all evidence comes from my own account.

## 15. Evidence still missing

- The demo video link on the cover.
