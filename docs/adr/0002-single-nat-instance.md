# ADR-0002: one NAT instance for both AZs instead of NAT Gateways

- Status: accepted
- Variant field: `monthly_budget_usd = 25`

## Context
App and DB subnets are private and need outbound internet for apt, get.k3s.io,
ECR, SSM and CloudWatch. A NAT Gateway in ap-southeast-2 costs $0.059/h + $0.059/GB: **$43/month
each**, $86 for one per AZ — well over the whole $25 budget (prices: evidence/pricing-ap-southeast-2.txt).

## Decision
- One **NAT instance** (`ci-dias-abris-5261-nat`, t4g.micro — the smallest Free-plan-eligible Graviton type (t4g.nano in the development account), Amazon Linux 2023, iptables
  MASQUERADE, `source_dest_check = false`) in public subnet AZ a, used by one private route table.
- A free **S3 gateway endpoint** so backups, attachments and bootstrap files bypass the NAT.

## Alternatives considered
| Option | Monthly | Trade-off |
|---|---|---|
| NAT Gateway per AZ | ~$86 | AZ-independent egress, managed; unaffordable |
| One NAT Gateway | ~$43 | managed, still over budget alone |
| **NAT instance (chosen)** | ~$7.7 + $3.65 IPv4 | we patch it; single point of failure for egress |
| No NAT, public IPs on every VM | ~$3.65/VM | violates "private app/db tiers" |

## Consequences
- (+) ~$11.4/month instead of $43–86.
- (−) Egress SPOF in AZ a. If AZ a is lost, private VMs in AZ b lose *outbound*
  internet, but **serving traffic is not affected** (ALB -> nodes -> DB is all inside the VPC,
  S3 goes through the endpoint). New nodes could not install k3s until the NAT is back.
- (−) We own patching (dnf-automatic security updates enabled) and the instance size limits throughput.
- Production fix: NAT Gateway per AZ, one private route table per AZ.
