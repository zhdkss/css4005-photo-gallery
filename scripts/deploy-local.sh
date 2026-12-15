#!/usr/bin/env bash
# Deploy the current commit from a workstation with the same steps as the CI
# deploy job (Learner Lab: session keys are not stored in GitHub).
#   build -> Trivy (HIGH/CRITICAL, fixed only) -> push :<sha> to ECR
#   -> render k8s/app -> S3 deploy/<sha>/manifests.yaml -> deploy-app.sh on the server (SSM)
#   scripts/deploy-local.sh
# Needs: Docker, kubectl (only for `kubectl kustomize`), the AWS CLI.
set -euo pipefail
cd "$(dirname "$0")/.."
PREFIX="${PREFIX:-ci-dias-abris-5261}"
TRIVY_IMAGE="${TRIVY_IMAGE:-aquasec/trivy:0.76.1}"
SHA=$(git rev-parse HEAD)
[ -z "$(git status --porcelain -- app Dockerfile requirements.txt k8s/app)" ] \
  || { echo "commit app/ and k8s/app changes first: the image tag is the commit SHA" >&2; exit 1; }

ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
REGION="${AWS_DEFAULT_REGION:-ap-southeast-2}"
REGISTRY="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"
IMAGE="$REGISTRY/$PREFIX/photo-gallery:$SHA"

echo "== build $IMAGE"
docker build -q --pull ${NO_CACHE:+--no-cache} -t "$IMAGE" . >/dev/null   # NO_CACHE=1 re-runs apt-get upgrade
echo "== scan"
MSYS_NO_PATHCONV=1 docker run --rm -v //var/run/docker.sock:/var/run/docker.sock "$TRIVY_IMAGE" image \
  --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 --quiet "$IMAGE"
echo "== push"
# No `docker login`: the Windows credential store rejects the long ECR token of an `aws login` session.
# A throw-away docker config hands the registry to the ECR credential helper (ships with Docker Desktop),
# which signs with the current AWS credentials, exported to the environment for this script only.
DCFG=$(mktemp -d)
printf '{"credHelpers":{"%s":"ecr-login"}}' "$REGISTRY" > "$DCFG/config.json"
DOCKER_CONFIG=$(cygpath -w "$DCFG" 2>/dev/null || echo "$DCFG"); export DOCKER_CONFIG   # docker.exe needs a Windows path
eval "$(aws configure export-credentials --format env)"
if aws ecr describe-images --repository-name "$PREFIX/photo-gallery" --image-ids imageTag="$SHA" >/dev/null 2>&1; then
  echo "tag $SHA already in ECR (tags are immutable) - reusing it"
else
  docker push -q "$IMAGE"
fi

PHOTOS="${PHOTOS_BUCKET:-$PREFIX-photos-syd}"
echo "== manifests -> s3://$PHOTOS/deploy/$SHA/"
TMP=$(mktemp -d .deploy.XXXX); trap 'rm -rf "$TMP"' EXIT
kubectl kustomize k8s/app | sed -e "s#IMAGE_PLACEHOLDER#$IMAGE#" -e "s#GIT_SHA_PLACEHOLDER#$SHA#" > "$TMP/manifests.yaml"
aws s3 cp "$TMP/manifests.yaml" "s3://$PHOTOS/deploy/$SHA/manifests.yaml" --sse AES256 --no-progress >/dev/null

echo "== deploy-app.sh $SHA"
scripts/ssm-run.sh k3s-server "/usr/local/sbin/deploy-app.sh $SHA"
URL=$(scripts/alb-url.sh)
for _ in $(seq 1 30); do [ "$(curl -sk -o /dev/null -w '%{http_code}' "$URL/readyz")" = 200 ] && break; sleep 5; done
curl -sk "$URL/info"; echo
