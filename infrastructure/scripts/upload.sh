#!/usr/bin/env bash
#test
set -Eeuo pipefail

HOST="${1:?Usage: upload.sh SERVER_IP}"

USER="deploy"
KEY="$HOME/.ssh/habit_deploy_office"
REMOTE_DIR="/opt/habit-api"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

SSH_OPT=(
  -i "$KEY"
  -o IdentitiesOnly=yes
  -o StrictHostKeyChecking=yes
)

echo "$REMOTE_DIR/nginx"
# Create directories
ssh "${SSH_OPT[@]}" "$USER@$HOST" "
  mkdir -p '$REMOTE_DIR/nginx'
  mkdir -p '$REMOTE_DIR/migrations'
  mkdir -p '$REMOTE_DIR/releases'
  chmod 700 '$REMOTE_DIR/releases'
"

# Upload Compose configuration
scp "${SSH_OPT[@]}" \
  "$ROOT_DIR/infrastructure/production/compose.yaml" \
  "$ROOT_DIR/infrastructure/production/migrate-release.yaml" \
  "$USER@$HOST:$REMOTE_DIR/"

# Upload NGINX configuration
scp "${SSH_OPT[@]}" \
  "$ROOT_DIR/infrastructure/production/nginx/default.conf" \
  "$USER@$HOST:$REMOTE_DIR/nginx"

scp "${SSH_OPT[@]}" \
  "$ROOT_DIR/infrastructure/production/.env" \
  "$USER@$HOST:$REMOTE_DIR/"

# Upload migrations
scp "${SSH_OPT[@]}" \
  "$ROOT_DIR"/migrations/*.sql \
  "$USER@$HOST:$REMOTE_DIR/migrations/"

# Upload scripts
scp "${SSH_OPT[@]}" \
  "$ROOT_DIR/infrastructure/scripts/deploy.sh" \
  "$ROOT_DIR/infrastructure/scripts/init.sh" \
  "$USER@$HOST:$REMOTE_DIR/"

# Set permissions and validate scripts
ssh "${SSH_OPT[@]}" "$USER@$HOST" "
  cd '$REMOTE_DIR' &&
  chmod 700 deploy.sh init.sh &&
  bash -n deploy.sh &&
  bash -n init.sh
"

echo "Infrastructure uploaded successfully"
