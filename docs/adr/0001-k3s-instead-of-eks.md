# ADR-0001: k3s on an autoscaled VM group instead of EKS

- Status: accepted
- Variant field: `cluster = managed-k8s-if-credits`, `monthly_budget_usd = 25`

## Context
The variant allows a managed cluster *if the account has the credits*. The project was developed in an
AWS Academy Learner Lab (no EKS budget) and runs in my own account, which has $100 of promotional credits.
EKS charges $0.10/h for the control plane alone: **$73/month**, about three times the variant's
**$25 monthly budget cap**, before any node, load balancer or NAT; the credits would be gone in about a month
and the budget alert would fire in the first week. The credits exist, but the budget cap is a hard limit of the
variant, so a managed control plane does not fit. The assignment FAQ allows `k3s-on-autoscaled-vms`
in that case if the reason is explained in an ADR.

## Decision
Build `k3s-on-autoscaled-vms`:
- one k3s **server** VM (`ci-dias-abris-5261-k3s-server`, t3.small, app subnet AZ a, fixed IP 10.80.10.10)
  from launch template `ci-dias-abris-5261-lt-k3s-server`;
- k3s **agents** in ASG `ci-dias-abris-5261-asg-k3s-agents` (min 2 / max 4, both app subnets)
  from launch template `ci-dias-abris-5261-lt-k3s-agent`; agents read the join token from
  SSM at boot and join `https://10.80.10.10:6443`;
- the k3s server node runs Prometheus; app pods are kept on agents with node affinity.

## Alternatives considered
| Option | Monthly 24/7 | Why not |
|---|---|---|
| EKS + managed node group | ~$73 control plane + nodes | breaks the $25 cap |
| k3s-fixed-3-nodes | similar to ours | no node-level autoscaling to demonstrate |
| 3-server embedded-etcd k3s HA | +1–2 VMs | more cost; control-plane HA not required |

## Consequences
- (+) Fits the budget; same Kubernetes API, HPA, Ingress, rolling updates.
- (+) Two scaling levels: HPA (pods) + ASG target tracking (nodes).
- (−) The single server is a control-plane SPOF. If AZ a fails, running pods keep
  serving (data plane is independent), but no rescheduling until the server returns
  (it is rebuilt by `terraform apply`). Documented in the zone drill.
- (−) We operate k3s ourselves: upgrades (channel pinned to `v1.33`), node cleanup
  (`prune-nodes.timer` deletes nodes the ASG terminated), no IRSA (pods use the node role).
- (−) Node scaling is CPU-based, not pending-pod based (no cluster-autoscaler).
