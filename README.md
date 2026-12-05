# Campus maps POIs — a production-grade platform on AWS

**CSS4005 Cloud Infrastructure Construction, final project.** Resource prefix `ci-suanbai-baisultan-6350`.

A small FastAPI service that stores campus points of interest (buildings, entrances, canteens, the library) runs on a **self-built platform**. The platform is a 3-tier VPC in two zones, a k3s cluster on autoscaled EC2, an ALB with HTTPS, self-hosted MySQL (primary and replica) plus ClickHouse, S3 with presigned URLs, IAM roles with no keys, SSM secrets, CloudWatch alarms and logs, and GitHub Actions with OIDC, image and IaC scans, and deploy and rollback gated by readiness. Terraform defines all of it, and it is rebuilt from code for every work session.

> Started from the course template [weeebdev-edu/css4005-final-project](https://github.com/weeebdev-edu/css4005-final-project). The app is mostly unchanged. What is added is the platform around it, plus two app changes the variant needs: a configurable password policy and presigned download URLs.

## Architecture

```mermaid
flowchart LR
  user((Users)) -->|HTTPS 443 / 80→443| alb[ALB ci-…-alb<br/>public 10.93.0.0/24 + 10.93.1.0/24<br/>self-signed cert]
  subgraph vpc[VPC 10.93.0.0/16 · us-east-1]
    subgraph a[us-east-1a]
      nat[NAT GW]
      srv[k3s server t3.small<br/>10.93.10.10]
      ag1[k3s agent<br/>app 10.93.10.0/24]
      my1[(MySQL primary<br/>10.93.20.10 + EBS)]
      ch[(ClickHouse<br/>10.93.20.20)]
    end
    subgraph b[us-east-1b]
      ag2[k3s agent<br/>app 10.93.11.0/24]
      ag3[k3s agent<br/>scaled by ASG]
      my2[(MySQL replica<br/>10.93.21.10 + EBS)]
    end
  end
  alb -->|NodePort 30080 → Traefik → /readyz| ag1 & ag2 & ag3
  ag1 & ag2 & ag3 -->|3306| my1
  ag1 & ag2 & ag3 -->|8123| ch
  my1 -.->|GTID binlog over TLS| my2
  my1 -->|hourly mysqldump| s3[(S3 ci-…-files<br/>versioning · lifecycle · BPA)]
  ag1 & ag2 & ag3 -->|presigned URLs| s3
  ecr[(ECR scan on push)] --> ag1 & ag2 & ag3
  ssm[(SSM Parameter Store<br/>SecureString)] --> srv & ag1 & my1 & ch
  gha[GitHub Actions<br/>OIDC] -->|push image| ecr
  gha -->|SSM port-forward 6443| srv
  cw[CloudWatch<br/>alarms · dashboard · logs] --> sns[SNS email]
```

| Tier | Zone a | Zone b | Route |
|---|---|---|---|
| public (ALB, NAT) | 10.93.0.0/24 | 10.93.1.0/24 | 0.0.0.0/0 → IGW |
| app (k3s) | 10.93.10.0/24 | 10.93.11.0/24 | 0.0.0.0/0 → NAT, S3 → gateway endpoint |
| db (MySQL, ClickHouse) | 10.93.20.0/24 | 10.93.21.0/24 | 0.0.0.0/0 → NAT, S3 → gateway endpoint |

Security groups are chained by reference: internet → `alb-sg` (80/443) → `node-sg` (30080) → `mysql-sg` (3306) and `clickhouse-sg` (8123). A stateless NACL on the db subnets is a second layer. There is no SSH anywhere, and operators use SSM Session Manager. Architecture decisions: [docs/adr](docs/adr).

## Variant applied

| Field | Value | Where it is applied |
|---|---|---|
| theme | Campus maps POIs | `APP_NAME` in [k8s/app/configmap.yaml](k8s/app/configmap.yaml); items are campus POIs |
| resource_prefix | ci-suanbai-baisultan-6350 | [terraform/terraform.tfvars](terraform/terraform.tfvars) → every resource name, plus a `Project` tag through `default_tags` |
| vpc_cidr | 10.93.0.0/16 | [modules/network](terraform/modules/network/main.tf): 6 × /24 subnets |
| traffic_pattern | spiky | ASG target tracking with 1-minute metrics ([cluster](terraform/modules/cluster/main.tf)); HPA scales up with no stabilization window ([hpa.yaml](k8s/app/hpa.yaml)); [k6 spike test](scripts/k6/spike.js) |
| rpo | 1 h | DLM snapshot every 1 h, `mysqldump` timer every 60 min, async replication ([database](terraform/modules/database)) |
| rto | 30 min | [db-failover.sh](scripts/drills/db-failover.sh) and [db-restore-test.sh](scripts/drills/db-restore-test.sh) print the measured time |
| monthly_budget_usd | 40 | AWS Budget with alerts at 50/80/100 % and a forecast alert ([bootstrap](terraform/bootstrap/main.tf)) |
| db_engine | mysql | MySQL primary in 1a and replica in 1b on EC2, GTID replication |
| clickhouse_required | yes | ClickHouse VM, `CLICKHOUSE_URL` from SSM |
| cluster | k3s-on-autoscaled-vms | k3s server, plus agents in an ASG (min 2, max 4, two zones) that join with a token from SSM |
| hpa_cpu_target | 70 | [k8s/app/hpa.yaml](k8s/app/hpa.yaml) `averageUtilization: 70`, min 2 |
| password_min_length | 14 | MySQL `validate_password.length=14`, app `PASSWORD_MIN_LENGTH=14`, CI test [tests/test_variant.py](tests/test_variant.py) |
| password_require_symbol | no | `validate_password.special_char_count=0`, [app/security.py](app/security.py), `random_password special=false` |
| alert_cpu_pct | 70 | CloudWatch alarm `…-agents-cpu-above-70` ([monitoring](terraform/modules/monitoring/main.tf)) |
| alert_5xx_per_min | 20 | CloudWatch alarm `…-5xx-above-20-per-min` (target 5xx + ALB 5xx) |
| backup_retention_days | 30 | DLM retains 30 days; the S3 lifecycle rule expires `backups/` after 30 days |

CI checks that the variant values stay consistent between `terraform.tfvars`, the manifests and the app (`tests/test_variant.py`).

## Repository layout

```
app/                     FastAPI service (template) + password policy + presigned URLs
tests/                   pytest: app, variant policy, presigned URLs (moto for S3)
terraform/
  bootstrap/             persistent: state bucket, ECR, GitHub OIDC role, SNS, $40 budget
  terraform.tfvars       the variant (no secrets)
  main.tf                wires the modules
  templates/             common VM bootstrap (packages, AWS CLI, CloudWatch agent, no SSH)
  modules/network        VPC, 6 subnets, IGW, NAT, routes, S3 endpoint, NACL on db subnets
  modules/security       security groups chained by reference
  modules/iam            one least-privilege instance role per VM role
  modules/secrets        random_password → SSM SecureString
  modules/storage        S3 bucket: versioning, SSE, BPA, TLS-only, lifecycle
  modules/database       MySQL primary/replica + EBS + DLM, ClickHouse (startup scripts in templates/)
  modules/cluster        k3s server, agent launch template + ASG + scaling, ALB + HTTPS
  modules/monitoring     log groups, 7 alarms, dashboard, saved Logs Insights queries
k8s/app/                 Namespace, ConfigMap, Deployment, Service, Ingress, HPA, PDB (kustomize)
k8s/logging/             Fluent Bit DaemonSet → CloudWatch Logs
k8s/monitoring/          kube-prometheus-stack (k3s HelmChart), PodMonitor, Grafana dashboard
scripts/                 kube-tunnel, CI deploy/rollback, drills (failover, restore, zone, self-healing), k6
.github/workflows/       ci.yml (lint → test → gitleaks → IaC → build → scan → push → deploy), rollback.yml
docs/                    ADRs, report draft, runbook
```

## Deploy it

Prerequisites: an AWS account (Free plan with credits is enough, with free-tier instance types only), AWS CLI v2 configured for it, the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html), Terraform ≥ 1.10, kubectl, jq.

```bash
# 1. Once: persistent pieces (state bucket, ECR, CI role, alerts, budget)
cd terraform/bootstrap
export TF_VAR_alert_email="you@example.com"     # personal: never commit it
terraform init && terraform apply
# confirm the SNS subscription email; then in GitHub → Settings → Variables:
#   AWS_ROLE_ARN = $(terraform output -raw github_deploy_role_arn)

# 2. Each session: the platform (~6–8 min)
cd ..
terraform init && time terraform apply

# 3. Deploy the app: set DEPLOY_ENABLED=true and re-run CI on main, or by hand:
scripts/ci/deploy.sh <account>.dkr.ecr.us-east-1.amazonaws.com/ci-suanbai-baisultan-6350/campus-app:<sha>
curl -k "$(terraform -chdir=terraform output -raw app_url)/info"

# 4. kubectl through SSM (the k3s API is never exposed)
source scripts/kube-tunnel.sh
kubectl get nodes -L topology.kubernetes.io/zone

# 5. Always: tear down after the session
terraform -chdir=terraform destroy
```

The step-by-step runbook for evidence and drills is in [docs/RUNBOOK.ru.md](docs/RUNBOOK.ru.md), and the report draft is in [docs/REPORT.md](docs/REPORT.md).

## Cost

The full platform running 24/7 is about $150/month (≈ $0.21/hour): NAT ≈ $33, ALB ≈ $22, 3 × t3.small k3s ≈ $45, ClickHouse ≈ $15, 2 × t3.micro MySQL ≈ $15, public IPv4 ≈ $11, EBS ≈ $8. Because that is over the $40 cap, the platform only runs while it is being worked on, and `terraform destroy` follows every session. The bootstrap stack costs cents. Optimizations used: a single NAT, the S3 gateway endpoint, free-tier instance types, 7-day log retention, S3 lifecycle to STANDARD_IA, an ECR lifecycle that keeps 15 images, and the destroy-between-sessions model.

## The application

### Run it locally (5 minutes)

You need Docker with Compose.

```bash
cp .env.example .env            # edit the values; never commit .env
docker compose up --build       # app + PostgreSQL
curl localhost:8000/readyz      # {"ready":true,...}
curl -X POST localhost:8000/api/items -H 'content-type: application/json' -d '{"title":"hello"}'
```

Other local setups:

```bash
# MySQL instead of PostgreSQL: switch DB_URL in .env to the mysql line, then
docker compose --profile mysql up --build
# ClickHouse analytics: uncomment CLICKHOUSE_URL in .env, then
docker compose --profile clickhouse up --build
# Prometheus (:9090) + Grafana (:3000, admin / GRAFANA_ADMIN_PASSWORD) with a ready dashboard
docker compose --profile monitoring up --build
# Port already taken on your machine? APP_PORT=8080 GRAFANA_PORT=3300 docker compose ...
```

Run the tests and the linter without Docker:

```bash
make venv && make test && make lint
```

### Configuration (environment variables)

Every setting is an environment variable. **Any secret can instead be read from
a file**: set `NAME_FILE=/path/to/file` (this is how Kubernetes and Docker
secrets are mounted).

| Variable | Required | Example / default | Meaning |
|---|---|---|---|
| `SECRET_KEY` | **yes** | 48 random chars | App secret. The app refuses to start if it's missing or shorter than 32 characters. |
| `DB_URL` | **yes** | `postgresql+psycopg://app_rw:${DB_PASSWORD}@db:5432/campus` | Database. Use `mysql+pymysql://...` for MySQL. |
| `DB_PASSWORD` | if `DB_URL` has `${DB_PASSWORD}` | from your secret manager | Filled into `DB_URL` and URL-encoded by the app. |
| `CLICKHOUSE_URL` | no | `clickhouse://analytics:PW@clickhouse:8123/campus` | Enables the ClickHouse events table. |
| `STORAGE_BACKEND` | no | `local` · `s3` · `gcs` | Where attachments go. |
| `BUCKET` | for s3/gcs | `ivanov-230103-files` | Bucket name (or a folder for `local`). |
| `APP_NAME` | no | `campus-app` | Shown on the home page. |
| `APP_OWNER` | no | `Ivanov Ivan (230103001)` | **Put your name and ID here.** Shown on `/` and `/info`. |
| `APP_VERSION`, `GIT_SHA` | no | set by your CI | Shown on `/info`; useful to prove which release is running. |
| `LOG_LEVEL`, `LOG_FORMAT` | no | `INFO`, `json` | Logging. Keep JSON in production. |
| `PASSWORD_MIN_LENGTH` | no | `14` | Used by the password checker (variant: 14). |
| `PASSWORD_REQUIRE_SYMBOL` | no | `false` | Whether the checker requires a symbol (variant: no). |
| `ATTACHMENT_URL_TTL` | no | `300` | Lifetime in seconds of presigned download links (max 3600). |

Cloud credentials are **not** configured here. boto3 (AWS) and
google-cloud-storage (GCP) use their default credential chains: an instance
role or service account in the cloud, `AWS_ENDPOINT_URL` for local emulators.
Never put access keys in the image, the repo or `.env` files you commit.

### Endpoints

| Method & path | What it does |
|---|---|
| `GET /` | HTML page with app name, owner, version and the host that served it |
| `GET /info` | JSON: version, git sha, hostname, db engine, storage backend |
| `GET /healthz` | Liveness: the process is up (no dependencies checked) |
| `GET /readyz` | Readiness: database and storage reachable, else **503** |
| `GET /metrics` | Prometheus: `http_requests_total`, `http_request_duration_seconds`, `items_total`, `db_up` |
| `GET/POST /api/items` | List (with `limit`, `offset`) / create items |
| `GET/PUT/DELETE /api/items/{id}` | Read / update / delete one item |
| `POST/GET /api/items/{id}/attachment` | Upload / download a file (multipart field `file`, max 10 MB) |
| `GET /api/items/{id}/attachment/url?ttl=300` | Short-lived **presigned S3 URL** (local backend: app-signed link) |
| `GET /api/files/{id}?exp=…&sig=…` | Download through an app-signed link (local backend only), 403 after expiry |
| `POST /api/admin/check-password` | `{"password": "..."}` → which policy rules pass (variant: 14 chars, symbol not required) |

Interactive API docs: `http://localhost:8000/docs`.
