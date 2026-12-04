# ADR 0004: Self-signed TLS certificate on the ALB

**Status:** accepted

## Context
HTTPS on the load balancer is required. The project has no domain name, and ACM public certificates need DNS or email validation of a domain.

## Decision
Terraform (`tls` provider) generates an RSA key and a self-signed certificate for the ALB DNS name and imports it into ACM. The HTTPS listener uses the `ELBSecurityPolicy-TLS13-1-2-2021-06` policy (TLS 1.2 and 1.3 only). Port 80 answers with a 301 redirect to 443.

## Alternatives considered
- Buy a domain (about $3 to $12 per year) with Route 53 ($0.50/month) and an ACM certificate validated by DNS: no browser warning. This is the production answer.
- HTTP only: fails the requirement.

## Consequences
- Browsers and curl warn ("not trusted"), so use `curl -k`. Traffic is still encrypted, but users cannot verify the server, so a man-in-the-middle remains possible.
- The private key is in Terraform state, which is protected (ADR 0007).
