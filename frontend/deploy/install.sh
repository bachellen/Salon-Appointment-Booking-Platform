#!/usr/bin/env bash
# Installs and starts the web tier (React build served by Nginx) on an Amazon Linux 2023
# (ARM) instance. Plan B only: used while CloudFront is unavailable.
#
# Called by the web tier's EC2 user data (from the Terraform repo) after it has:
#   1. installed packages: nginx git amazon-cloudwatch-agent openssl
#   2. written /etc/salon/web.env (AWS_DEFAULT_REGION, SITE_BUCKET, LOG_PREFIX)
#   3. cloned this repository at a pinned commit into /opt/salon/app
#
# Safe to run more than once. Runs as root. No secrets, no database: these servers only
# read the site bucket.
set -euo pipefail

DEPLOY=/opt/salon/app/frontend/deploy
ENV_FILE=/etc/salon/web.env
# Only for local testing in a container without systemd/IMDS. Never set on EC2.
NO_SYSTEMD="${SALON_INSTALL_NO_SYSTEMD:-0}"

log() { echo "[install-web] $*"; }
set -a; . "$ENV_FILE"; set +a
: "${SITE_BUCKET:?SITE_BUCKET must be set in $ENV_FILE}"
: "${LOG_PREFIX:?LOG_PREFIX must be set in $ENV_FILE}"

log "TLS certificate for the ALB -> instance hop (self-signed, this instance only, created once)"
install -d -m 755 /etc/nginx/tls
if [ ! -s /etc/nginx/tls/server.key ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=$(cat /proc/sys/kernel/hostname)" \
    -keyout /etc/nginx/tls/server.key -out /etc/nginx/tls/server.crt 2>/dev/null
  chmod 600 /etc/nginx/tls/server.key
fi

log "nginx config, sync script, sync timer"
install -m 644 "$DEPLOY/nginx.conf" /etc/nginx/nginx.conf
install -m 755 "$DEPLOY/sync-site.sh" /usr/local/bin/salon-sync-site
install -m 644 "$DEPLOY/salon-sync-site.service" /etc/systemd/system/salon-sync-site.service
install -m 644 "$DEPLOY/salon-sync-site.timer" /etc/systemd/system/salon-sync-site.timer
nginx -t

log "React build from s3://$SITE_BUCKET (if this fails, the 5-minute timer retries)"
/usr/local/bin/salon-sync-site || log "WARNING: first sync failed"

log "CloudWatch agent config (log group prefix: $LOG_PREFIX)"
CW_CONFIG=/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
install -d "$(dirname "$CW_CONFIG")"
sed "s|__LOG_PREFIX__|$LOG_PREFIX|g" "$DEPLOY/cloudwatch-agent.json" > "$CW_CONFIG"

if [ "$NO_SYSTEMD" = "1" ]; then
  log "container test mode: skipping systemd and CloudWatch agent start"
  exit 0
fi

log "start services"
systemctl daemon-reload
systemctl enable --now nginx
systemctl restart nginx
systemctl enable --now salon-sync-site.timer   # re-sync the front end every 5 minutes
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s -c "file:$CW_CONFIG"

log "local smoke test"
curl -fsSk https://127.0.0.1/health >/dev/null && log "healthy"
