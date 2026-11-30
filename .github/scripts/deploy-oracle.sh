#!/usr/bin/env bash
set -Eeuo pipefail

DEPLOY_DIR="${1:?deployment directory is required}"
IMAGE_TAG="${2:?immutable image tag is required}"
APP_PORT="${3:?health-check port is required}"
IMAGE_REPOSITORY="ghcr.io/growthquantix/tradingbot"
COMPOSE_FILE="$DEPLOY_DIR/docker-compose.prod.yml"
PRODUCTION_ENV_FILE="$DEPLOY_DIR/.env.production"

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
if [[ ! -f "$COMPOSE_FILE" || ! -f "$PRODUCTION_ENV_FILE" ]]; then
  echo "Expected production Compose file or server-side environment file is missing."
  exit 2
fi

# Fail closed unless the server explicitly opts into paper trading.
if ! grep -Eq '^[[:space:]]*ENABLE_PAPER_TRADING[[:space:]]*=[[:space:]]*true([[:space:]]*(#.*)?)?$' "$PRODUCTION_ENV_FILE"; then
  echo "Deployment blocked: .env.production must explicitly set ENABLE_PAPER_TRADING=true."
  exit 3
fi

export PORT="$APP_PORT"
docker compose -f "$COMPOSE_FILE" config --quiet

PREVIOUS_IMAGE_ID="$(docker image inspect "$IMAGE_REPOSITORY:latest" --format '{{.Id}}' 2>/dev/null || true)"
if [[ -z "$PREVIOUS_IMAGE_ID" ]]; then
  echo "Deployment blocked: no known-good backend image is cached for rollback."
  exit 4
fi

echo "Pulling immutable image $IMAGE_TAG."
docker pull "$IMAGE_REPOSITORY:$IMAGE_TAG"
docker image tag "$IMAGE_REPOSITORY:$IMAGE_TAG" "$IMAGE_REPOSITORY:latest"

echo "Updating backend only; database and Redis services will not be recreated."
docker compose -f "$COMPOSE_FILE" up -d --no-deps backend

HEALTH_URL="http://127.0.0.1:$APP_PORT/health"
for attempt in $(seq 1 30); do
  if curl --fail --silent --show-error --max-time 5 "$HEALTH_URL" >/dev/null 2>&1; then
    echo "Deployment health check passed for commit $IMAGE_TAG."
    exit 0
  fi
  sleep 5
done

echo "Health check failed; attempting to restore the previous backend image."
if [[ -n "$PREVIOUS_IMAGE_ID" ]]; then
  docker image tag "$PREVIOUS_IMAGE_ID" "$IMAGE_REPOSITORY:latest"
  docker compose -f "$COMPOSE_FILE" up -d --no-deps backend
else
  echo "No previous backend image was available for automatic rollback."
fi
exit 1
