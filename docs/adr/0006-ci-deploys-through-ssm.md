# ADR-0006: CI deploys through SSM Run Command, the k3s API stays private

- Status: accepted

## Context
GitHub-hosted runners are on the internet; the k3s API (6443) is in a private subnet and
must not be exposed.

## Decision
- CI authenticates with **GitHub OIDC** to role `ci-dias-abris-5261-role-github-ci` (trust limited to
  `repo:<owner>/<repo>:ref:refs/heads/main` / environment `production`, plus the same subjects with GitHub's
  immutable IDs `repo:<owner>@<id>/<repo>@<id>:…`). Fallback for an account without an OIDC role (Learner Lab):
  short-lived lab session keys in GitHub Secrets (documented).
- CI pushes the image (`:<git-sha>`, immutable ECR tags), renders the manifests, uploads them to
  `s3://ci-dias-abris-5261-photos-syd/deploy/<sha>/` and runs `/usr/local/sbin/deploy-app.sh <sha>` on the
  server through `ssm:SendCommand` — allowed only on instances tagged `Role=k3s-server`.
- `deploy-app.sh` applies, then `kubectl rollout status --timeout=240s`: the job fails if the new
  pods never become Ready. Rollback = workflow `rollback` (previous SHA or `rollout undo`).

## Alternatives considered
- Public API endpoint with IP allow-list: GitHub runner IPs change; exposes the control plane.
- Self-hosted runner in the VPC: one more VM to patch and pay for.
- GitOps (Argo CD / Flux): best practice, but another controller on a 2 GB server.

## Consequences
- No kubeconfig ever leaves the server; no inbound port opened for CI.
- SSM command output is the deploy log (kept in SSM history).
