# ADR 0001: One NAT Gateway for both zones

**Status:** accepted

## Context
The app and db subnets in both zones need outbound internet (packages, SSM, CloudWatch, ECR, get.k3s.io). The variant budget is $40/month. A NAT Gateway costs about $33/month plus $0.045/GB, before its public IPv4.

## Decision
One NAT Gateway in public subnet a (`10.93.0.0/24`), shared by both zones through a single private route table. A free S3 gateway endpoint carries S3 traffic (backups, attachments, ECR layers) so it never touches the NAT.

## Alternatives considered
- One NAT per zone: the AWS-recommended HA layout, but it doubles the most expensive line of the bill (about +$33/month).
- NAT instance (fck-nat on t4g.nano, about $3/month): cheapest, but it is another VM to patch and monitor.
- No NAT, only VPC endpoints: needs interface endpoints for SSM, logs, monitoring and ECR (about $7/month each) and still breaks apt and get.k3s.io.

## Consequences
- If zone a fails, the private subnets of zone b lose outbound internet. Running pods keep serving traffic, because inbound goes through the ALB and the database is inside the VPC. New nodes in zone b cannot bootstrap until zone a returns. This shows up in the zone drill, and the report states it.
- Cross-AZ data charges for zone b egress are small at this traffic level.
