#!/usr/bin/env bash
# Installs and starts the Salon API on an Amazon Linux 2023 (ARM) instance.
#
# Called by the EC2 user data (from the Terraform repo) after it has:
#   1. installed packages: python3.12 python3.12-pip nginx git amazon-cloudwatch-agent logrotate openssl
#   2. written /etc/salon/salon.env (non-secret settings: hosts, ARNs, LOG_PREFIX)
#   3. cloned this repository at a pinned commit into /opt/salon/app
#
# Safe to run more than once. Runs as root.
set -euo pipefail

APP_DIR=/opt/salon/app
BACKEND="$APP_DIR/backend"
VENV=/opt/salon/venv
ENV_FILE=/etc/salon/salon.env
DEPLOY="$BACKEND/deploy"
# Only for local testing in a container without systemd/IMDS. Never set on EC2.
NO_SYSTEMD="${SALON_INSTALL_NO_SYSTEMD:-0}"

log() { echo "[install] $*"; }

log "service user"
id salon >/dev/null 2>&1 || useradd --system --home-dir /opt/salon --shell /sbin/nologin salon
install -d -o salon -g salon -m 750 /var/log/salon
chown root:salon "$ENV_FILE" && chmod 640 "$ENV_FILE"

log "python virtualenv + dependencies (ARM wheels from PyPI via the NAT gateway)"
[ -x "$VENV/bin/python" ] || python3.12 -m venv "$VENV"
"$VENV/bin/pip" install --quiet --upgrade pip
"$VENV/bin/pip" install --quiet -r "$BACKEND/requirements.txt"

log "static files for Django admin (served by WhiteNoise under /api/static/)"
set -a; . "$ENV_FILE"; set +a
cd "$BACKEND"
"$VENV/bin/python" manage.py collectstatic --noinput --verbosity 0

log "database migrations (advisory lock: only one instance migrates at a time)"
runuser -u salon -- "$VENV/bin/python" manage.py migrate_locked

log "TLS certificate for the ALB -> instance hop (self-signed, this instance only, created once)"
install -d -m 755 /etc/nginx/tls
if [ ! -s /etc/nginx/tls/server.key ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=$(cat /proc/sys/kernel/hostname)" \n    -keyout /etc/nginx/tls/server.key -out /etc/nginx/tls/server.crt 2>/dev/null
  chmod 600 /etc/nginx/tls/server.key
fi

log "nginx, systemd unit, logrotate"
install -m 644 "$DEPLOY/nginx.conf" /etc/nginx/nginx.conf
install -m 644 "$DEPLOY/salon-api.service" /etc/systemd/system/salon-api.service
install -m 644 "$DEPLOY/logrotate-salon" /etc/logrotate.d/salon
nginx -t

log "CloudWatch agent config (log group prefix: ${LOG_PREFIX:?LOG_PREFIX must be set in $ENV_FILE})"
CW_CONFIG=/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
install -d "$(dirname "$CW_CONFIG")"
sed "s|__LOG_PREFIX__|$LOG_PREFIX|g" "$DEPLOY/cloudwatch-agent.json" > "$CW_CONFIG"

if [ "$NO_SYSTEMD" = "1" ]; then
  log "container test mode: skipping systemd and CloudWatch agent start"
  exit 0
fi

log "start services"
systemctl daemon-reload
systemctl enable --now salon-api nginx
systemctl restart salon-api nginx
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s -c "file:$CW_CONFIG"

log "local smoke test"
for i in $(seq 1 30); do
  if curl -fsSk https://127.0.0.1/health >/dev/null; then log "healthy"; exit 0; fi
  sleep 2
done
log "API did not become healthy"; journalctl -u salon-api --no-pager | tail -50; exit 1
