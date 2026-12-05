# ADR-0005: SSM Parameter Store SecureString for all secrets

- Status: accepted

## Context
Secrets: DB passwords (admin, app_rw, app_ro, repl, backup, exporter), ClickHouse password,
SECRET_KEY, k3s join token, Grafana admin. Secrets Manager costs $0.40/secret/month
(~$4/month here) and is blocked in some Learner Lab setups.

## Decision
- Terraform generates every value with `random_password` (24 chars, ≥2 symbols, variant policy
  min 15 + symbol, proven by `terraform test`) and stores it as **SecureString** under
  `/ci-dias-abris-5261/...` (KMS `aws/ssm`). `ignore_changes = [value]` so rotations are not reverted.
- VMs read only their own paths with their instance role at boot; the k3s server builds the
  Kubernetes Secret `photo-gallery-secrets` from SSM (`sync-secrets.timer`, hourly) and pods
  mount it as files (`*_FILE`, mode 0440, group = app uid).
- No secret in git, user data, images, tfvars or outputs. **The values are in Terraform state**:
  the state lives in a private, versioned, KMS-encrypted, TLS-only S3 bucket, never in git.

## Alternatives considered
- Secrets Manager: built-in rotation lambdas, cross-account sharing; costs money, not needed.
- External Secrets Operator: nicer k8s integration; one more controller on a small cluster.
- Generating passwords on the VMs: keeps them out of state but makes rebuilds non-reproducible.

## Consequences
- Rotation is our script (`scripts/rotate-app-rw.sh`, dual-password, zero downtime).
- Anyone who can read the state bucket can read the passwords -> bucket access = admin only.
