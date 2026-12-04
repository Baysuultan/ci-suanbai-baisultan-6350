# ADR 0006: SSM Parameter Store SecureString instead of Secrets Manager

**Status:** accepted

## Context
All credentials (MySQL admin, app_rw, app_ro and repl, the ClickHouse password, SECRET_KEY, the k3s token, the Grafana admin password) must live in a cloud secret manager and be fetched at boot or deploy time with an IAM role.

## Decision
Terraform generates the credentials with `random_password` (24 characters, letters and digits, which meets the variant policy of minimum length 14 with no symbol) and stores them as SSM Parameter Store `SecureString` under `/ci-suanbai-baisultan-6350/…`, encrypted with the AWS-managed `aws/ssm` key. Each IAM role can read only its own path: `db/*`, `clickhouse/*`, `app/*` or `k3s/token`.

## Alternatives considered
- Secrets Manager: built-in rotation with Lambda, but $0.40 per secret per month (about $3.60/month for 9 secrets) and extra Lambda setup.
- A customer-managed KMS key: better audit and key policy control, but $1/month.

## Consequences
- No automatic rotation. The report has the manual zero-downtime rotation plan for `app_rw`: create the new password, run `ALTER USER … RETAIN CURRENT PASSWORD`, sync the Secret, restart the pods, then `DISCARD OLD PASSWORD`.
- The values are also in Terraform state (ADR 0007).
