# CSS4005 Final Project Report: Campus maps POIs

> Draft generated from the course report template. Headings are unchanged. Every `TODO(evidence)` needs a screenshot from `docs/evidence/` (prefix `ci-suanbai-baisultan-6350` visible), a command output, or a link to a file and line. Export to PDF when it is complete.

## 0. Cover

| | |
|---|---|
| Student | Suanbay Baysultan, ID 67692 |
| Course / stream | CSS4005-ENG-? |
| Track | AWS (own account, Free plan with credits) |
| Region / zones | `us-east-1`, zones `us-east-1a`, `us-east-1b` |
| Repository | https://github.com/Baysuultan/ci-suanbai-baisultan-6350 (public) |
| Demo video (if torn down) | TODO |
| Submission date | TODO |

## 1. Variant applied

| Field | My value | Where it is applied (file / screenshot) |
|---|---|---|
| theme | Campus maps POIs | `APP_NAME` in `k8s/app/configmap.yaml`; items are campus points of interest. TODO(evidence): `/` page |
| resource_prefix | ci-suanbai-baisultan-6350 | `terraform/terraform.tfvars` `name_prefix`; `default_tags.Project`. TODO(evidence): Tag Editor list |
| vpc_cidr | 10.93.0.0/16 | `terraform/modules/network/main.tf`, 6 subnets (section 3) |
| traffic_pattern | spiky | ASG target tracking (CPU 60 %, 1-minute metrics), HPA with no scale-up stabilization; k6 spike test (section 5) |
| rpo | 1 h | DLM snapshot every 1 h, `mysqldump` every 60 min to S3, async GTID replication (section 7) |
| rto | 30 min | restore test and failover drill timings (section 7) |
| monthly_budget_usd | 40 | AWS Budget `ci-suanbai-baisultan-6350-monthly-40usd` at 50/80/100 % (`terraform/bootstrap/main.tf`) |
| db_engine | mysql | primary `10.93.20.10` (1a), replica `10.93.21.10` (1b) |
| clickhouse_required | yes | ClickHouse VM `10.93.20.20`, `CLICKHOUSE_URL` from SSM |
| cluster | k3s-on-autoscaled-vms | k3s server, plus agent ASG min 2 / max 4 over two zones, `terraform/modules/cluster/main.tf` |
| hpa_cpu_target | 70 | `k8s/app/hpa.yaml` |
| password_min_length | 14 | MySQL `validate_password.length=14`, `PASSWORD_MIN_LENGTH=14`, `tests/test_variant.py` |
| password_require_symbol | no | `validate_password.special_char_count=0`, `app/security.py`, `random_password special=false` |
| alert_cpu_pct | 70 | alarm `ci-suanbai-baisultan-6350-agents-cpu-above-70` |
| alert_5xx_per_min | 20 | alarm `ci-suanbai-baisultan-6350-5xx-above-20-per-min` |
| backup_retention_days | 30 | DLM `retain_rule` 30 days; S3 lifecycle `backups/` expiring after 30 days |

## 2. Architecture

### 2.1 Diagram
See the README diagram. TODO: export it as an image (draw.io or Mermaid) and insert it here.

### 2.2 Shared responsibility
AWS handles physical security, the hypervisor, the network fabric, the durability of EBS, S3 and SSM, and the managed services (ALB, NAT, CloudWatch). I handle the guest OS (patching with unattended-upgrades), k3s, MySQL and ClickHouse (installation, configuration, replication, backups, restore, failover, upgrades), security groups, NACLs, IAM policies, secret handling, TLS configuration and cost. Because I self-host the database, backups, failover, patching and monitoring of MySQL are all my job. RDS would take those over.

### 2.3 Architecture Decision Records (≥ 4)
See `docs/adr/`: 0001 single NAT, 0002 k3s on an ASG behind the ALB, 0003 MySQL async GTID replication with manual failover, 0004 self-signed TLS, 0005 ClickHouse on its own VM, 0006 SSM Parameter Store, 0007 persistent bootstrap stack with an ephemeral platform.

## 3. Networking

| Tier | Zone | CIDR | Route table |
|---|---|---|---|
| public | 1a / 1b | 10.93.0.0/24 / 10.93.1.0/24 | `…-rt-public`: 0.0.0.0/0 → IGW |
| app | 1a / 1b | 10.93.10.0/24 / 10.93.11.0/24 | `…-rt-private`: 0.0.0.0/0 → NAT (1a), S3 → gateway endpoint |
| db | 1a / 1b | 10.93.20.0/24 / 10.93.21.0/24 | `…-rt-private` |

| SG | Inbound | Source | Why |
|---|---|---|---|
| alb-sg | 80, 443 | 0.0.0.0/0 | only public entry point; 80 redirects to 443 |
| node-sg | 30080 | alb-sg | ALB to Traefik NodePort |
| node-sg | 6443, 10250, 8472/udp, 9100 | node-sg | k3s API, kubelet, flannel VXLAN, node-exporter |
| mysql-sg | 3306 | node-sg | app pods (SNAT to node IP) to MySQL |
| mysql-sg | 3306 | mysql-sg | replication |
| clickhouse-sg | 8123 | node-sg | app to ClickHouse HTTP |

The second layer is a NACL on the db subnets. It allows 3306 from the app /23 and the db /23, and 8123 from the app /23. It then explicitly denies 3306, 8123 and 9000–9009 from 0.0.0.0/0 before the ephemeral-port allow, and everything else is denied implicitly. TODO(evidence): `nc -zv` timeouts to 3306 from the internet and from the public tier.

## 4. Compute, Linux and the Kubernetes cluster
- Startup scripts: `terraform/templates/common.sh.tftpl` (unattended-upgrades, AWS CLI, CloudWatch agent, SSH disabled), `modules/cluster/templates/k3s-*.sh.tftpl`, `modules/database/templates/{mysql,clickhouse}.sh.tftpl`. Secrets are read from SSM at boot and never written into user data.
- Hardening: MySQL runs as `mysql`, ClickHouse as `clickhouse`, the backup timer as `mysqlbackup` (socket auth, no password), the app container as UID 10001 with a read-only root filesystem and all capabilities dropped. IMDSv2 is required everywhere. Access is through SSM Session Manager only. TODO(evidence): `systemctl status`, `ss -tulpn`.
- Cluster: TODO(evidence) `kubectl get nodes -L topology.kubernetes.io/zone`.
- Workload: Deployment with 2+ replicas, requests and limits, `/healthz` and `/readyz` probes, zone topology spread, Service, Ingress, ConfigMap. The Secret `campus-secrets` is created from SSM by the k3s server at boot and by CI on every deploy. TODO(evidence).
- HPA 70 %: TODO(evidence) `kubectl get hpa`.
- Rolling update and rollback: TODO(evidence) `kubectl rollout history`, the rollback workflow run.
- Node and zone drill: TODO(evidence) output of `scripts/drills/zone-drill.sh`.

## 5. Load balancing and auto scaling
- ALB in both public subnets. HTTP:80 redirects with 301 to HTTPS:443 (TLS 1.2/1.3 policy). The target group listens on 30080 and health-checks `/readyz`.
- Pods: HPA at 70 % CPU, min 2, max 8, scaling up 100 % or 4 pods per 15 s, scaling down 1 pod per minute after 5 minutes. Nodes: ASG target tracking at 60 % CPU, min 2, max 4, with 1-minute detailed monitoring. This fits the spiky pattern: fast scale-out and slow scale-in.
- Load test: TODO(evidence) k6 summary plus graphs of pods, nodes, requests and latency.
- Self-healing: TODO(evidence) `scripts/drills/self-healing.sh`.
- HTTPS: a self-signed certificate imported into ACM (ADR 0004). TODO(evidence): the browser warning and the certificate details.

## 6. Storage
- Bucket `ci-suanbai-baisultan-6350-files`: versioning, SSE-S3, Block Public Access, ownership enforced, TLS-only policy. Lifecycle: `items/` moves to STANDARD_IA after 30 days and noncurrent versions expire after 7 days; `backups/` expires after 30 days; incomplete uploads are aborted after 7 days.
- Presigned URLs: `GET /api/items/{id}/attachment/url?ttl=…` returns a SigV4 URL, 300 s by default. TODO(evidence): it works, then returns `AccessDenied / Request has expired` after the TTL.
- The DB data disk is a separate encrypted gp3 volume at `/var/lib/mysql`. DLM snapshots it every hour and keeps 30 days. TODO(evidence): the snapshot list.

## 7. Self-hosted database
- MySQL (Ubuntu 24.04 package) runs as primary in 1a and replica in 1b with GTID replication over TLS. TODO(evidence): `SHOW REPLICA STATUS\\G`.
- ClickHouse: the app writes `create`, `update`, `delete`, `attach` and `presign` events. TODO(evidence): `SELECT action, count() …`.
- Roles: `admin@localhost` (owner), `app_rw` and `app_ro` limited to `10.93.10.0/255.255.254.0`, `repl` limited to the db /23 with TLS required. TODO(evidence): `scripts/drills/db-checks.sh` showing the denied actions.
- Password policy: `validate_password` with length 14, MEDIUM, special_char_count 0. TODO(evidence): weak password rejected, and the `/api/admin/check-password` output.
- Backups: snapshots every hour plus `mysqldump` every hour means RPO ≤ 1 h.
- Restore test: TODO(evidence) `scripts/drills/db-restore-test.sh`, duration compared with the 30-minute RTO.
- Failover: TODO(evidence) `scripts/drills/db-failover.sh`, downtime and data loss.
- Self-hosted vs RDS: TODO comparison table (backups, patching, failover, monitoring, cost, effort) and conclusion.

## 8. Identity and secrets
- Roles: `…-k3s-agent-role` and `…-k3s-server-role` (ECR pull on one repository, S3 `items/*`, logs, the join token; the server also reads `app/*` and writes the kubeconfig), `…-mysql-role` (`db/*`, S3 `backups/*`, logs), `…-clickhouse-role` (`clickhouse/*`, logs), `…-github-deploy` (OIDC limited to `main`: push to ECR, port-forwarding only to the k3s server, `app/*` and the kubeconfig), `…-dlm-role`. Known gap: pods share the node role, because k3s has no IRSA.
- Secrets live in SSM SecureString (ADR 0006). Files have mode 0400 on the VMs, and 0440 with group 10001 in pods.
- No secrets in git, images, user data or outputs: gitleaks runs in CI over the full history. The state bucket is private and encrypted.
- Rotation plan for `app_rw`: TODO.

## 9. Containers and CI/CD
- Pipeline (`.github/workflows/ci.yml`): ruff → pytest → gitleaks → terraform fmt/validate, Trivy IaC and kubeconform → docker build → Trivy image (fails on CRITICAL) → push to ECR with the git SHA tag (immutable) → deploy with `kubectl apply -k` and `rollout status`, with automatic `rollout undo` on failure. Rollback is a manual workflow.
- CI authenticates with GitHub OIDC to an IAM role, so there are no long-lived keys. TODO(evidence): a green run and a blocked run.

## 10. Security checks — findings table

| Check | Tool | Finding | Severity | Status (fixed / accepted + why) |
|---|---|---|---|---|
| Secret scan | gitleaks | TODO | | |
| Image scan | Trivy / ECR | TODO | | |
| IaC scan | Trivy config | ALB SG ingress 0.0.0.0/0 (AVD-AWS-0107) | CRITICAL | accepted: a public website needs 80/443; it is the only public ingress |
| IaC scan | Trivy config | SG egress 0.0.0.0/0 (AVD-AWS-0104) | CRITICAL | accepted: updates, SSM and ECR go out through the NAT; inbound is restricted |
| IaC scan | Trivy config | S3/ECR without a customer-managed KMS key | HIGH/LOW | accepted: SSE-S3/AES256 is encrypted at rest; a CMK costs $1/month (ADR 0006) |
| IaC scan | Trivy config | ALB is internet-facing | HIGH | accepted: by design |
| IaC scan | Trivy config | no VPC flow logs / S3 access logs | MEDIUM | accepted for cost; TODO |
| Password policy | DB + app + CI test | — | — | enforced in 3 places, tests pass |
| Network review | manual | only the ALB has 0.0.0.0/0 ingress | — | OK |
| Storage review | manual | BPA on, SSE everywhere, TLS-only | — | OK |
| IAM review | manual | pods share the node role | MEDIUM | accepted: no IRSA on k3s |
| TLS | manual | self-signed certificate | MEDIUM | accepted: no domain (ADR 0004) |

## 11. Infrastructure as Code
- Modules: network, security, iam, secrets, storage, database, cluster, monitoring, plus bootstrap. Manifests are in `k8s/`.
- State: S3 backend `ci-suanbai-baisultan-6350-tfstate` with `use_lockfile`, encrypted and versioned (ADR 0007).
- `terraform fmt -check` and `validate` run in CI.
- Destroy → apply: TODO(evidence) timing.

## 12. Monitoring and logging
- CloudWatch dashboard `ci-suanbai-baisultan-6350-platform` (ALB requests, 5xx, latency, targets, CPU, memory, ASG, replica lag, DB CPU, disk). Grafana (kube-prometheus-stack) shows app RED metrics, pod restarts and HPA replicas.
- Alarms (SNS email): CPU > 70 %, 5xx > 20/min, unhealthy targets, p95 > 1 s, replica lag > 300 s, MySQL disk > 80 % (×2). TODO(evidence): one alarm going to ALARM and back to OK.
- Logs: Fluent Bit sends pod logs to `/ci-suanbai-baisultan-6350/app`, and the CloudWatch agent sends MySQL and ClickHouse logs. The saved query `…/follow-request-id` follows one request. TODO(evidence).

## 13. High availability, Well-Architected and cost
- Zone drill: TODO.
- Well-Architected (one paragraph per pillar): TODO.
- Cost: the 24/7 estimate is about $150/month (README). Actual spend: TODO. Budget: TODO screenshot. Optimizations: a single NAT, the S3 gateway endpoint, free-tier instances, the destroy-between-sessions model, log retention of 7 days, lifecycle to IA, the ECR lifecycle policy.
- Teardown proof: TODO.

## 14. Reflection
TODO: the hardest problem, what to do differently, sources (k3s docs, AWS docs, the course template), and how AI assistants were used.
