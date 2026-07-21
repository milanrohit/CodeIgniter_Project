#!/bin/sh
# scripts/reset_clean.sh
# Full teardown and clean then rebuild and restart.
# Usage:
#   bash scripts/reset_clean.sh        # teardown, clean, rebuild, start
#   bash scripts/reset_clean.sh --fast # skip composer require dev tools reinstall
# Notes:
#   - Run from project root.
#   - This will remove volumes and vendor directory and composer.lock (use with care).

set -euo pipefail

FAST=false
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=true ;;
    --help) echo "Usage: $0 [--fast]"; exit 0 ;;
    *) echo "Unknown arg: $arg"; exit 2 ;;
  esac
done

echo "[1/7] Stop and remove containers, volumes, and orphans"
docker compose down --volumes --remove-orphans || true

echo "[2/7] Remove vendor, composer.lock and caches"
rm -rf vendor || true
rm -f composer.lock || true
rm -f .php-cs-fixer.cache || true

echo "[3/7] Prune dangling images (optional)"
docker image prune -f || true

echo "[4/7] Rebuild images (no cache)"
docker compose build --no-cache

echo "[5/7] Start app container to run composer"
docker compose up -d --no-deps app

echo "[6/7] Install composer dependencies inside container"
docker compose run --rm app composer install --no-interaction --prefer-dist

if [ "$FAST" = false ]; then
  echo "[7/7] (Optional) Reinstall dev tools (phpcs/php-cs-fixer/phpstan)"
  docker compose run --rm app composer require --dev squizlabs/php_codesniffer friendsofphp/php-cs-fixer phpstan/phpstan || true
else
  echo "[7/7] Skipping dev tools reinstall (--fast)"
fi

echo "Reset and rebuild complete. Start full stack:"
docker compose up -d
