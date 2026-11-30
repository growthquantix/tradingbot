#!/usr/bin/env bash
set -Eeuo pipefail

DEPLOY_DIR="${1:?deployment directory is required}"
IMAGE_TAG="${2:?immutable image tag is required}"
APP_PORT="${3:?health-check port is required}"
IMAGE_REPOSITORY="ghcr.io/growthquantix/tradingbot"
COMPOSE_FILE="$DEPLOY_DIR/docker-compose.prod.yml"
NEW_COMPOSE_FILE="$DEPLOY_DIR/docker-compose.prod.yml.new"
PRODUCTION_ENV_FILE="$DEPLOY_DIR/.env.production"
BACKUP_COMPOSE_FILE="$DEPLOY_DIR/docker-compose.prod.yml.backup.$IMAGE_TAG"

if [[ ! "$DEPLOY_DIR" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
  echo "Invalid deployment directory."
  exit 2
fi
if [[ ! "$IMAGE_TAG" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Image tag must be a full Git commit SHA."
  exit 2
fi
if [[ ! "$APP_PORT" =~ ^[0-9]{1,5}$ ]] || (( APP_PORT < 1 || APP_PORT > 65535 )); then
  echo "Invalid application port."
  exit 2
fi
if [[ ! -f "$COMPOSE_FILE" || ! -f "$NEW_COMPOSE_FILE" || ! -f "$PRODUCTION_ENV_FILE" ]]; then
  echo "Expected current Compose file, uploaded Compose file, or server-side environment file is missing."
  exit 2
fi

# Fail closed unless all server-side database and paper-mode settings are explicit.
for required_key in DATABASE_URL POSTGRES_USER POSTGRES_PASSWORD POSTGRES_DB ENABLE_PAPER_TRADING; do
  if ! grep -Eq "^[[:space:]]*${required_key}[[:space:]]*=.+" "$PRODUCTION_ENV_FILE"; then
    echo "Deployment blocked: required setting $required_key is missing from .env.production."
    exit 3
  fi
done
if ! grep -Eq '^[[:space:]]*ENABLE_PAPER_TRADING[[:space:]]*=[[:space:]]*true([[:space:]]*(#.*)?)?$' "$PRODUCTION_ENV_FILE"; then
  echo "Deployment blocked: .env.production must explicitly set ENABLE_PAPER_TRADING=true."
  exit 3
fi

export PORT="$APP_PORT"

# Keep a known-good Compose manifest before replacing it with the reviewed version.
cp "$COMPOSE_FILE" "$BACKUP_COMPOSE_FILE"
mv "$NEW_COMPOSE_FILE" "$COMPOSE_FILE"

if ! docker compose --env-file "$PRODUCTION_ENV_FILE" -f "$COMPOSE_FILE" config --quiet; then
  echo "New Compose configuration is invalid; restoring the previous manifest."
  cp "$BACKUP_COMPOSE_FILE" "$COMPOSE_FILE"
  exit 4
fi

PREVIOUS_IMAGE_ID="$(docker image inspect "$IMAGE_REPOSITORY:latest" --format '{{.Id}}' 2>/dev/null || true)"
if [[ -z "$PREVIOUS_IMAGE_ID" ]]; then
  echo "Deployment blocked: no known-good backend image is cached for rollback."
  cp "$BACKUP_COMPOSE_FILE" "$COMPOSE_FILE"
  exit 5
fi

echo "Pulling immutable image $IMAGE_TAG."
if ! docker pull "$IMAGE_REPOSITORY:$IMAGE_TAG"; then
  echo "Image pull failed; restoring the previous Compose manifest."
  cp "$BACKUP_COMPOSE_FILE" "$COMPOSE_FILE"
  exit 6
fi
if ! docker image tag "$IMAGE_REPOSITORY:$IMAGE_TAG" "$IMAGE_REPOSITORY:latest"; then
  echo "Image tagging failed; restoring the previous Compose manifest."
  cp "$BACKUP_COMPOSE_FILE" "$COMPOSE_FILE"
  exit 7
fi

echo "Updating backend only; PostgreSQL and Redis will not be recreated."
if ! docker compose --env-file "$PRODUCTION_ENV_FILE" -f "$COMPOSE_FILE" up -d --no-deps backend; then
  echo "Backend update failed; restoring the previous image and Compose manifest."
  docker image tag "$PREVIOUS_IMAGE_ID" "$IMAGE_REPOSITORY:latest" || true
  cp "$BACKUP_COMPOSE_FILE" "$COMPOSE_FILE"
  docker compose --env-file "$PRODUCTION_ENV_FILE" -f "$COMPOSE_FILE" up -d --no-deps backend || true
  exit 8
fi

HEALTH_URL="http://127.0.0.1:$APP_PORT/health"
for attempt in $(seq 1 30); do
  if curl --fail --silent --show-error --max-time 5 "$HEALTH_URL" >/dev/null 2>&1; then
    echo "Deployment health check passed for commit $IMAGE_TAG."
    exit 0
  fi
  sleep 5
done

echo "Health check failed; restoring the previous image and Compose manifest."
docker image tag "$PREVIOUS_IMAGE_ID" "$IMAGE_REPOSITORY:latest"
cp "$BACKUP_COMPOSE_FILE" "$COMPOSE_FILE"
docker compose --env-file "$PRODUCTION_ENV_FILE" -f "$COMPOSE_FILE" up -d --no-deps backend || true
exit 9
