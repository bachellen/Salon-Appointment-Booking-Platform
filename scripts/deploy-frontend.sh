#!/usr/bin/env bash
# Build the React front end, upload it to the private S3 site bucket, then publish it:
#   PLAN A (CloudFront):    invalidate the CloudFront cache.
#   PLAN B (no CloudFront): tell every web-tier server to copy the new build (SSM Run Command).
#
# Usage (Git Bash on Windows, or any bash). Easiest: read everything from Terraform outputs:
#   AWS_PROFILE=<profile> TF_DIR=../salon-aws-terraform/terraform scripts/deploy-frontend.sh
# or by hand:
#   AWS_PROFILE=<profile> scripts/deploy-frontend.sh <site-bucket-name> <cloudfront-distribution-id>
#   AWS_PROFILE=<profile> ASG_NAME=<web-asg> scripts/deploy-frontend.sh <site-bucket-name>   # plan B
#
# Needs: node/npm, AWS CLI v2, credentials allowed to write the bucket and invalidate the
# distribution (plan A) or send SSM commands (plan B).
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash: do not rewrite /usr/local/... in the SSM command

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUCKET="${1:-}"
DIST_ID="${2:-}"
ASG_NAME="${ASG_NAME:-}"

if [ -z "$BUCKET" ]; then
  : "${TF_DIR:?Pass <bucket> [<distribution-id>], or set TF_DIR to read Terraform outputs}"
  BUCKET="$(terraform -chdir="$TF_DIR" output -raw site_bucket_name)"
  DIST_ID="$(terraform -chdir="$TF_DIR" output -raw cloudfront_distribution_id)"
  ASG_NAME="$(terraform -chdir="$TF_DIR" output -raw web_asg_name)"
fi
if [ -z "$DIST_ID" ] && [ -z "$ASG_NAME" ]; then
  echo "Need a CloudFront distribution id (plan A) or ASG_NAME (plan B)" >&2; exit 1
fi
echo "Bucket: $BUCKET   Distribution: ${DIST_ID:-none}   ASG: ${ASG_NAME:-n/a}"

echo "1/4 build (API base /api: same origin as the page, CloudFront or the ALB routes it)"
cd "$ROOT/frontend"
npm ci --no-audit --no-fund
VITE_API_URL=/api npm run build

echo "2/4 upload hashed assets (file names change on every build, so cache them for a year)"
# No --delete here: browsers still holding the previous index.html can keep loading old assets.
aws s3 sync dist/assets "s3://$BUCKET/assets" \
  --cache-control "public,max-age=31536000,immutable"

echo "3/4 upload index.html and other files last (always revalidated by browsers)"
aws s3 sync dist "s3://$BUCKET" --exclude "assets/*" --delete \
  --cache-control "no-cache"

if [ -z "$DIST_ID" ]; then
  echo "4/4 plan B: every web-tier server copies the new build (SSM Run Command, no SSH)"
  CMD_ID="$(aws ssm send-command --document-name AWS-RunShellScript \
    --targets "Key=tag:aws:autoscaling:groupName,Values=$ASG_NAME" \
    --parameters 'commands=["/usr/local/bin/salon-sync-site"]' \
    --comment "salon front-end sync" --query Command.CommandId --output text)"
  for _ in $(seq 1 40); do
    STATUS="$(aws ssm list-commands --command-id "$CMD_ID" --query 'Commands[0].Status' --output text)"
    case "$STATUS" in Pending|InProgress) sleep 3 ;; *) break ;; esac
  done
  aws ssm list-command-invocations --command-id "$CMD_ID" \
    --query 'CommandInvocations[].[InstanceId,Status]' --output text
  [ "$STATUS" = "Success" ] || { echo "Sync status: $STATUS" >&2; exit 1; }
  echo "Done. Command $CMD_ID succeeded on all web instances."
  exit 0
fi

echo "4/4 invalidate CloudFront (one wildcard path; the first 1,000 paths a month are free)"
INV_ID="$(aws cloudfront create-invalidation --distribution-id "$DIST_ID" \
  --paths "/*" --query 'Invalidation.Id' --output text)"
aws cloudfront wait invalidation-completed --distribution-id "$DIST_ID" --id "$INV_ID"
echo "Done. Invalidation $INV_ID completed."
