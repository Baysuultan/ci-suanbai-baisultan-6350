# ADR 0002: k3s on an Auto Scaling Group, ALB to Traefik NodePort

**Status:** accepted

## Context
The variant requires `k3s-on-autoscaled-vms`: a k3s server plus agents in an ASG (min 2, two zones) that join the cluster at boot. The cloud load balancer has to reach the cluster and health-check `/readyz`.

## Decision
- One k3s server (t3.small) at a fixed IP `10.93.10.10` in app subnet a. It carries the taint `CriticalAddonsOnly`, so app pods run only on the agents.
- Agents come from a launch template with user data that reads the join token from SSM and installs k3s. They sit in an ASG over both app subnets (min 2, max 4) with target tracking on 60 % CPU, a little below the 70 % alarm.
- The bundled Traefik is exposed as NodePort 30080. The ALB target group is attached to the ASG and health-checks `/readyz` through Traefik and the Ingress. servicelb is disabled.
- Nodes pull images from ECR with the kubelet `ecr-credential-provider` and the node IAM role, so there is no image-pull secret in git.

## Alternatives considered
- AWS Load Balancer Controller with IP targets: it needs IRSA-like credentials and more IAM, which is too much for k3s.
- Three k3s servers with embedded etcd (HA control plane): about +$30/month, and it is not required by the variant.
- EKS: $73/month for the control plane alone, well over the budget.

## Consequences
- The single server is a single point of failure for the control plane. If it is down, the running pods and Traefik keep serving, but scheduling, HPA and deploys stop until Terraform recreates it. The report shows this.
- The ASG uses EC2 health checks, not ELB, because `/readyz` fails on every node until the first deploy and during a DB failover. ELB checks would then recycle healthy nodes in a loop.
- Node objects of terminated agents stay `NotReady` until someone deletes them (`kubectl delete node`).
