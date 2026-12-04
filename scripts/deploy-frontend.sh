#!/usr/bin/env bash
# Build the React front end, upload it to the private S3 site bucket, invalidate CloudFront.
#
# Usage (Git Bash on Windows, or any bash):
#   AWS_PROFILE=<profile> scripts/deploy-frontend.sh <site-bucket-name> <cloudfront-distribution-id>
# or read both from Terraform outputs:
#   AWS_PROFILE=<profile> TF_DIR=../salon-aws-terraform/terraform scripts/deploy-frontend.sh
#
# Needs: node/npm, AWS CLI v2, credentials allowed to write the bucket and invalidate the distribution.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUCKET="${1:-}"
DIST_ID="${2:-}"

if [ -z "$BUCKET" ] || [ -z "$DIST_ID" ]; then
  : "${TF_DIR:?Pass <bucket> <distribution-id>, or set TF_DIR to read Terraform outputs}"
  BUCKET="$(terraform -chdir="$TF_DIR" output -raw site_bucket_name)"
  DIST_ID="$(terraform -chdir="$TF_DIR" output -raw cloudfront_distribution_id)"
fi
echo "Bucket: $BUCKET   Distribution: $DIST_ID"

echo "1/4 build (API base /api: same origin, routed by CloudFront to the ALB)"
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

echo "4/4 invalidate CloudFront (one wildcard path; the first 1,000 paths a month are free)"
INV_ID="$(aws cloudfront create-invalidation --distribution-id "$DIST_ID" \
  --paths "/*" --query 'Invalidation.Id' --output text)"
aws cloudfront wait invalidation-completed --distribution-id "$DIST_ID" --id "$INV_ID"
echo "Done. Invalidation $INV_ID completed."
