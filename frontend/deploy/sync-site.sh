#!/usr/bin/env bash
# Web tier (plan B, no CloudFront yet): copy the React build from the private S3 site bucket
# and switch Nginx to it in one atomic step. Installed as /usr/local/bin/salon-sync-site.
#
# Runs at boot (install.sh), every 5 minutes (salon-sync-site.timer) and on every front-end
# deploy (scripts/deploy-frontend.sh sends it to all web instances with SSM Run Command).
# Read access comes from the web instance role.
set -euo pipefail

ENV_FILE=/etc/salon/web.env
set -a; . "$ENV_FILE"; set +a

if [ -z "${SITE_BUCKET:-}" ]; then
  echo "[sync-site] SITE_BUCKET is empty in $ENV_FILE: nothing to do"
  exit 0
fi

LIVE=/opt/salon/www                 # symlink Nginx serves from
RELEASES=/opt/salon/www-releases    # one folder per sync, last 3 kept for rollback
NEW="$RELEASES/$(date +%Y%m%d%H%M%S)-$$"
install -d -m 755 "$NEW"

# Start from the live release so only changed files are downloaded.
[ -e "$LIVE" ] && cp -a "$(readlink -f "$LIVE")/." "$NEW/"
aws s3 sync "s3://$SITE_BUCKET" "$NEW" --delete --only-show-errors
chmod -R a+rX "$NEW"

[ -f "$NEW/index.html" ] || echo "[sync-site] WARNING: no index.html in s3://$SITE_BUCKET yet"

# Atomic switch: a request sees either the old build or the new one, never a mix.
ln -sfn "$NEW" "$LIVE.tmp"
mv -Tf "$LIVE.tmp" "$LIVE"
echo "[sync-site] live: $NEW ($(find "$NEW" -type f | wc -l) files)"

# Keep the newest 3 releases. Sort by NAME (it starts with the sync time), not by mtime:
# "cp -a dir/." copies the old release's mtime onto the new folder, so mtimes do not show
# which release is newest. Never delete the folder that is live.
CURRENT="$(readlink -f "$LIVE")"
ls -1d "$RELEASES"/*/ | sed 's#/$##' | sort -r | tail -n +4   | while read -r old; do [ "$old" = "$CURRENT" ] || rm -rf "$old"; done
