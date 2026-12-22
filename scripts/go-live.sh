#!/usr/bin/env bash
# One-time AWS setup, run from the owner's laptop. Safe to run again if it stops halfway.
# Sign in first:  aws login --profile sdp-personal
# Usage:          scripts/go-live.sh <aws-account-id> <budget-alert-email>
set -euo pipefail
cd "$(dirname "$0")/.."

ACCOUNT=${1:?usage: scripts/go-live.sh <aws-account-id> <budget-alert-email>}
EMAIL=${2:?usage: scripts/go-live.sh <aws-account-id> <budget-alert-email>}
export AWS_PROFILE=${AWS_PROFILE:-sdp-personal}
export AWS_REGION=ap-southeast-2
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN # leftover keys would override the sign-in
export MSYS_NO_PATHCONV=1 # stops Git Bash rewriting arguments that look like paths
FN=secure-delivery-demo
BUCKET="sdp-tfstate-$ACCOUNT"

die() { echo "STOPPED: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }

# This profile fetches fresh credentials whenever Terraform needs them, so they cannot expire at a prompt.
TF_PROFILE=sdp-terraform
tf() { AWS_PROFILE=$TF_PROFILE terraform -chdir=infra "$@"; }

step "Checking tools and the AWS account"
for tool in aws terraform docker gh curl; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done
docker info >/dev/null 2>&1 || die "Docker is not running"
ACTUAL=$(aws sts get-caller-identity --query Account --output text) ||
  die "not signed in; run: aws login --profile $AWS_PROFILE"
[ "$ACTUAL" = "$ACCOUNT" ] || die "profile $AWS_PROFILE is signed in to account $ACTUAL, not $ACCOUNT"

# "aws login" does not save the region, and the README's commands rely on it.
aws configure set region "$AWS_REGION" --profile "$AWS_PROFILE"
aws configure set region "$AWS_REGION" --profile "$TF_PROFILE"
aws configure set credential_process \
  "aws configure export-credentials --profile $AWS_PROFILE --format process" --profile "$TF_PROFILE"

step "State bucket $BUCKET"
if ! aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  aws s3api create-bucket --bucket "$BUCKET" \
    --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
fi
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption --bucket "$BUCKET" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

step "Terraform settings"
PREFIX=$(gh api 'repos/{owner}/{repo}/actions/oidc/customization/sub' --jq '.sub_claim_prefix // empty')
[ -n "$PREFIX" ] || die "GitHub did not return an OIDC subject prefix for this repository"
cat > infra/terraform.tfvars <<EOF
budget_email        = "$EMAIL"
github_oidc_subject = "$PREFIX:environment:production"
EOF
tf init -input=false -reconfigure -backend-config="bucket=$BUCKET"

step "Image repository"
tf apply -target=aws_ecr_repository.app
ECR_URL=$(tf output -raw ecr_repository_url)

step "First image"
# Lambda cannot be created before its image exists.
if aws ecr describe-images --repository-name "$FN" --image-ids imageTag=bootstrap >/dev/null 2>&1; then
  echo "Already pushed"
else
  aws ecr get-login-password | docker login --username AWS --password-stdin "${ECR_URL%%/*}"
  docker buildx build --provenance=false --platform linux/amd64 --target final -t "$ECR_URL:bootstrap" --push .
fi

step "Everything else"
tf apply
ROLE_ARN=$(tf output -raw pipeline_role_arn)
FUNCTION_URL=$(tf output -raw function_url)

step "Checking the public URL"
curl -fsS --retry 10 --retry-delay 3 --retry-all-errors "${FUNCTION_URL%/}/health" ||
  die "the function URL does not answer; deploys stay off"

step "GitHub settings"
gh secret set AWS_ROLE_ARN --body "$ROLE_ARN"
gh secret set ECR_REPOSITORY_URL --body "$ECR_URL"
gh secret set FUNCTION_URL --body "$FUNCTION_URL"
# Last on purpose: a half-finished setup must never deploy.
gh variable set DEPLOY_ENABLED --body true

step "Done. First release: gh workflow run pipeline.yml --ref main"
