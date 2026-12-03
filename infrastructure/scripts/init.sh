#!/usr/bin/env bash

set -Eeuo pipefail

HEALTHCHECK_URL="http://127.0.0.1:8082/healthz"

# Validate commit SHA
SHA="${1:?Usage: init.sh COMMIT_SHA REPOSITORY_PATH APP_DIR PROJECT_NAME}"
IMAGE_REPOSITORY="${2:?Usage: init.sh COMMIT_SHA REPOSITORY_PATH APP_DIR PROJECT_NAME}"
APP_DIR="${3:?Usage: init.sh COMMIT_SHA REPOSITORY_PATH APP_DIR PROJECT_NAME}"
PROJECT_NAME="${4:?Usage: init.sh COMMIT_SHA REPOSITORY_PATH APP_DIR PROJECT_NAME}"

if [[ ! "$SHA" =~ ^[0-9a-f]{40}$ ]]; then
    echo "ERROR: Invalid commit SHA"
    exit 1
fi

IMAGE="$IMAGE_REPOSITORY:$SHA"

cd "$APP_DIR"

########## Start checking ###########
# Check required files
echo "Checking required files..."

REQUIRED_FILES=(
    ".env"
    "compose.yaml"
    "migrate-release.yaml"
    "nginx/default.conf"
    "deploy.sh"
)

for file in "${REQUIRED_FILES[@]}"; do
    if [[ ! -s "$file" ]]; then
        echo "ERROR: Required file missing or empty: $file"
        exit 1
    fi
done

# Check migrations
shopt -s nullglob
MIGRATIONS=(migrations/*.sql)

if (( ${#MIGRATIONS[@]} == 0 )); then
    echo "ERROR: SQL migrations not found"
    exit 1
fi

# Check Docker
echo "Checking Docker..."

docker info >/dev/null
docker compose version >/dev/null

# Prevent accidental initialization of an existing deployment
if [[ -e image.env ]]; then
    echo "WARN: image.env already exists"
    echo "The initialization process is not required"
    exit 0
fi

RELEASE_DIR="$APP_DIR/releases/$SHA"

#if [[ -e "$RELEASE_DIR" ]]; then
#    echo "WARN: Release directory already exists"
#    echo "The initialization process is not required"
#    exit 0
#fi

EXISTING_CONTAINERS="$(
    docker ps -aq \
        --filter "label=com.docker.compose.project=$PROJECT_NAME"
)"

if [[ -n "$EXISTING_CONTAINERS" ]]; then
    echo "WARN: Project containers already exist"
    echo "The initialization process is not required"
    exit 0
fi
############ Stop checking ###########

############ Start init #############

# Prevent concurrent initialization and deployment
exec 9>"$APP_DIR/deploy.lock"

if ! flock -n 9; then
    echo "ERROR: Another deployment is running"
    exit 1
fi

# Protect secrets
chmod 600 .env
umask 077

# Prevent shell environment from overriding image.env
unset HABIT_IMAGE

# Download application image
echo "Pulling image: $IMAGE"

docker pull "$IMAGE"

# Create image configuration
printf 'HABIT_IMAGE=%s\n' "$IMAGE" > image.env.tmp

mv image.env.tmp image.env

COMPOSE=(
    docker compose
    --env-file .env
    --env-file image.env
    -p "$PROJECT_NAME"
)

# Validate Compose configuration
echo "Validating Compose configuration..."

"${COMPOSE[@]}" config --quiet

# Prepare initial release
#echo "Preparing release: $SHA"

#mkdir -p releases
#chmod 700 releases

#STAGING_DIR="$(mktemp -d "$APP_DIR/releases/.init-$SHA-XXXXXX")"

#mkdir -p "$STAGING_DIR/migrations"

#cp "${MIGRATIONS[@]}" "$STAGING_DIR/migrations/"

#mv -T "$STAGING_DIR" "$RELEASE_DIR"

# Start PostgreSQL
echo "Starting PostgreSQL..."

"${COMPOSE[@]}" up -d --wait --wait-timeout 120 db

# Apply release migrations
echo "Applying database migrations..."

RELEASE_MIGRATIONS_DIR="$RELEASE_DIR/migrations" \
"${COMPOSE[@]}" \
    -f compose.yaml \
    -f migrate-release.yaml \
    run --rm --no-deps migrate

# Start API and NGINX
echo "Starting API and NGINX..."

"${COMPOSE[@]}" up -d api1 nginx

# Verify application
echo "Waiting for application healthcheck..."

healthy=false

for attempt in {1..15}; do
    RUNNING_IMAGE="$(
        docker inspect "${PROJECT_NAME}-api1-1" \
            --format '{{.Config.Image}}' \
            2>/dev/null || true
    )"

    if [[ "$RUNNING_IMAGE" == "$IMAGE" ]] &&
       curl --fail --silent \
           --connect-timeout 2 \
           --max-time 5 \
           "$HEALTHCHECK_URL" >/dev/null; then

        healthy=true
        break
    fi

    echo "Healthcheck attempt: $attempt/15"

    sleep 2
done

if [[ "$healthy" != true ]]; then
    echo "ERROR: Application failed healthcheck"
    echo "Inspect containers and logs before recovery"
    exit 1
fi

# Show deployment status
"${COMPOSE[@]}" ps

echo ""
echo "Initialization completed successfully"
echo "Project: $PROJECT_NAME"
echo "Image: $IMAGE"
echo "Healthcheck: OK"

