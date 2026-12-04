# ADR 0007: Persistent bootstrap stack, ephemeral platform, protected state

**Status:** accepted

## Context
The full platform costs about $150/month running 24/7 (about $0.21/h), against a $40/month cap. AWS Free plan credits pay for it, but the platform has to be torn down between work sessions. Some pieces must survive teardown: the state, the image registry, the CI role, alarm email subscriptions and the budget.

## Decision
- `terraform/bootstrap` (applied once, kept): the S3 state bucket (private, SSE, versioning, TLS-only, `prevent_destroy`), ECR, the GitHub OIDC provider with the deploy role, the SNS alerts topic and the $40 budget. Its own state is local and git-ignored.
- `terraform/` (the platform): applied per session and destroyed after. Its state is in the S3 backend with native lockfile locking (`use_lockfile = true`).
- The state holds generated passwords and the TLS private key. Only the account owner can read the bucket, which is encrypted and versioned. Outputs never include secrets.

## Consequences
- `terraform destroy` → `terraform apply` rebuilds everything. The report records how long it takes.
- MySQL backups in the files bucket are deleted together with the platform (`force_destroy`). For a real system, they would go to a separate bucket in the persistent stack, with Object Lock.
