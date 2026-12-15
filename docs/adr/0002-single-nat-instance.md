# ADR-0002: one NAT instance for both AZs instead of NAT Gateways

- Status: accepted
- Variant field: `monthly_budget_usd = 25`

## Context
App and DB subnets are private and need outbound internet for apt, get.k3s.io,
ECR, SSM and CloudWatch. A NAT Gateway costs $0.045/h + $0.045/GB: **$33/month
each**, $66 for one per AZ — over the whole budget.

## Decision
- One **NAT instance** (`ci-dias-abris-5261-nat`, t4g.micro — the smallest Free-plan-eligible Graviton type; t4g.nano in the development account —, Amazon Linux 2023, iptables
  MASQUERADE, `source_dest_check = false`) in public subnet AZ a, used by one private route table.
- A free **S3 gateway endpoint** so backups, attachments and bootstrap files bypass the NAT.

## Alternatives considered
| Option | Monthly | Trade-off |
|---|---|---|
| NAT Gateway per AZ | ~$66 | AZ-independent egress, managed; unaffordable |
| One NAT Gateway | ~$33 | managed, still over budget alone |
| **NAT instance (chosen)** | ~$3 + $3.6 IPv4 | we patch it; single point of failure for egress |
| No NAT, public IPs on every VM | ~$3.6/VM | violates "private app/db tiers" |

## Consequences
- (+) ~$6.6/month instead of $33–66.
- (−) Egress SPOF in AZ a. If AZ a is lost, private VMs in AZ b lose *outbound*
  internet, but **serving traffic is not affected** (ALB -> nodes -> DB is all inside the VPC,
  S3 goes through the endpoint). New nodes could not install k3s until the NAT is back.
- (−) We own patching (dnf-automatic security updates enabled) and the instance size limits throughput.
- Production fix: NAT Gateway per AZ, one private route table per AZ.
