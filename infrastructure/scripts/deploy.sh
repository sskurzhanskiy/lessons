#!/usr/bin/env bash
set -Eeuo pipefail

exec 9>/opt/habit-api/deploy.lock

if ! flock -n 9; then
  echo "ERROR: Another deployment is running"
  exit 1
fi

cd /opt/habit-api

SHA="${1:?Usage: deploy.sh COMMIT_SHA}"

if [[ ! "$SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo "ERROR: Invalid commit SHA"
  exit 1
fi

RELEASE_MIGRATIONS_DIR="/opt/habit-api/releases/$SHA/migrations"

if [[ ! -d "$RELEASE_MIGRATIONS_DIR" ]]; then
  echo "ERROR: Release migrations directory missing"
  exit 1
fi

COMPOSE=(
  docker compose
  --env-file .env
  --env-file image.env
  -p habit-prod
)

OLD_IMAGE="$(sed -n 's/^HABIT_IMAGE=//p' image.env)"

if [[ -z "$OLD_IMAGE" ]]; then
  echo "ERROR: Current image not found"
  exit 1
fi

IMAGE_REPOSITORY="${OLD_IMAGE%:*}"
NEW_IMAGE="$IMAGE_REPOSITORY:$SHA"

echo "Current image: $OLD_IMAGE"
echo "New image: $NEW_IMAGE"

# Download before changing production configuration
docker pull "$NEW_IMAGE"

RELEASE_MIGRATIONS_DIR="$RELEASE_MIGRATIONS_DIR" \
docker compose \
  --env-file .env \
  --env-file image.env \
  -f compose.yaml \
  -f migrate-release.yaml \
  -p habit-prod run \
  --rm migrate

cp image.env image.env.backup

DEPLOY_SUCCESS=false
ROLLBACK_REQUIRED=false

rollback() {
  echo "Restoring previous API image..."

  cp image.env.backup image.env.tmp || return 1
  mv image.env.tmp image.env || return 1

  "${COMPOSE[@]}" up -d --no-deps --force-recreate api1 || return 1

  for attempt in {1..15}; do
    RUNNING_IMAGE="$(
      docker inspect habit-prod-api1-1 \
      --format '{{.Config.Image}}' 2>/dev/null || true
    )"

    if [[ "$RUNNING_IMAGE" == "$OLD_IMAGE" ]] &&
      curl --fail --silent \
	--connect-timeout 2 \
	--max-time 5 \
	http://127.0.0.1:8082/healthz >/dev/null; then
      echo "Previous API restored"
      return 0
    fi

    sleep 2
  done

  echo "ERROR: Rollback healthcheck failed"
  return 1
}

cleanup() {
  local status=$?

  trap - EXIT

  if  [[ "$DEPLOY_SUCCESS" != true ]] &&
      [[ "$ROLLBACK_REQUIRED" == true ]]; then
    rollback || echo "CRITICAL: Manual recovery required"
  fi

  if [[ "$DEPLOY_SUCCESS" == true ]]; then
    rm -f image.env.backup
  fi

  exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Update the selected image
printf 'HABIT_IMAGE=%s\n' "$NEW_IMAGE" > image.env.tmp
ROLLBACK_REQUIRED=true
mv image.env.tmp image.env

"${COMPOSE[@]}" up -d --no-deps api1

healthy=false

for attempt in {1..15}; do
  RUNNING_IMAGE="$(
    docker inspect habit-prod-api1-1 \
      --format '{{.Config.Image}}' 2>/dev/null || true
  )"

  if [[ "$RUNNING_IMAGE" == "$NEW_IMAGE" ]] &&
    curl --fail --silent \
      --connect-timeout 2 \
      --max-time 5 \
      http://127.0.0.1:8082/healthz >/dev/null; then
    healthy=true
    break
  fi

  sleep 2
done

if [[ "$healthy" != true ]]; then
  echo "ERROR: New API failed healthcheck"
  exit 1
fi

DEPLOY_SUCCESS=true

echo "Deployment successful: $NEW_IMAGE"
