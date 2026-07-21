mkdir -p scripts
cat > scripts/prune_remove_all.sh <<'SH'
#!/bin/sh
# scripts/prune_remove_all.sh
# Destructive cleanup: stop compose, remove containers, images, volumes, networks, caches.
# Usage:
#   bash scripts/prune_remove_all.sh --dry-run
#   bash scripts/prune_remove_all.sh --force --all-images --volumes --networks
#   bash scripts/prune_remove_all.sh --target my-org --force
# Options:
#   --dry-run     Show what would be removed; do not delete anything.
#   --force       Skip interactive confirmation.
#   --all-images  Remove all images (not only dangling). Use with caution.
#   --volumes     Remove unused volumes (implies heavy prune).
#   --networks    Remove unused networks (implies heavy prune).
#   --containers  Remove all containers (running + stopped).
#   --target X    Only remove images/containers matching X (substring match).
# Notes:
#   - Run from project root. Requires Docker daemon running.
#   - Always run with --dry-run first to inspect.
set -euo pipefail

DRY_RUN=false
FORCE=false
ALL_IMAGES=false
REMOVE_VOLUMES=false
REMOVE_NETWORKS=false
REMOVE_CONTAINERS=false
TARGET=""

usage() {
  cat <<EOF
Usage: $0 [--dry-run] [--force] [--all-images] [--volumes] [--networks] [--containers] [--target <pattern>]
Examples:
  $0 --dry-run
  $0 --force --all-images --volumes --networks
  $0 --target ghcr.io/your-org --force
EOF
  exit 0
}

# parse args
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --force) FORCE=true; shift ;;
    --all-images) ALL_IMAGES=true; shift ;;
    --volumes) REMOVE_VOLUMES=true; shift ;;
    --networks) REMOVE_NETWORKS=true; shift ;;
    --containers) REMOVE_CONTAINERS=true; shift ;;
    --target) TARGET="$2"; shift 2 ;;
    --help) usage ;;
    *) echo "Unknown arg: $1"; usage ;;
  esac
done

timestamp() { date +"%Y-%m-%d %H:%M:%S"; }
log() { printf "%s %s\n" "$(timestamp)" "$1"; }
err() { printf "%s ERROR: %s\n" "$(timestamp)" "$1" >&2; exit 1; }

# checks
command -v docker >/dev/null 2>&1 || err "docker not found in PATH. Start Docker and try again."
if ! docker info >/dev/null 2>&1; then
  err "Docker daemon not responding. Start Docker and try again."
fi

log "Starting cleanup script (dry-run=${DRY_RUN})"

# gather lists
COMPOSE_PRESENT=false
[ -f docker-compose.yml ] && COMPOSE_PRESENT=true

ALL_CONTAINERS=$(docker ps -a -q || true)
RUNNING_CONTAINERS=$(docker ps -q || true)
STOPPED_CONTAINERS=$(docker ps -a -f "status=exited" -q || true)
DANGLING_IMAGES=$(docker images -f "dangling=true" -q || true)
ALL_IMAGES_IDS=$(docker images -q | sort -u || true)
UNUSED_VOLUMES=$(docker volume ls -qf "dangling=true" || true)
UNUSED_NETWORKS=$(docker network ls --filter "dangling=true" -q || true)

# images not used by any container (candidates for aggressive removal)
IMAGES_IN_USE=$(docker ps -a --format '{{.Image}}' | xargs -r -n1 docker images --format '{{.ID}}' 2>/dev/null | sort -u || true)
IMAGES_NOT_IN_USE=$(comm -23 <(printf "%s\n" $ALL_IMAGES_IDS | sort) <(printf "%s\n" $IMAGES_IN_USE | sort) || true)

# targeted filters
if [ -n "$TARGET" ]; then
  TARGET_IMAGE_IDS=$(docker images --format '{{.ID}} {{.Repository}}:{{.Tag}}' | awk -v t="$TARGET" 'index($0,t)>0 {print $1}' || true)
  TARGET_CONTAINER_IDS=$(docker ps -a --format '{{.ID}} {{.Image}} {{.Names}}' | awk -v t="$TARGET" 'index($0,t)>0 {print $1}' || true)
else
  TARGET_IMAGE_IDS=""
  TARGET_CONTAINER_IDS=""
fi

# summary
echo
log "Summary of candidates"
[ -n "$ALL_CONTAINERS" ] && echo "  All containers: $(echo "$ALL_CONTAINERS" | wc -w)" || echo "  All containers: 0"
[ -n "$RUNNING_CONTAINERS" ] && echo "  Running containers: $(echo "$RUNNING_CONTAINERS" | wc -w)" || echo "  Running containers: 0"
[ -n "$STOPPED_CONTAINERS" ] && echo "  Stopped containers: $(echo "$STOPPED_CONTAINERS" | wc -w)" || echo "  Stopped containers: 0"
[ -n "$DANGLING_IMAGES" ] && echo "  Dangling images: $(echo "$DANGLING_IMAGES" | wc -w)" || echo "  Dangling images: 0"
[ -n "$ALL_IMAGES_IDS" ] && echo "  Total images: $(echo "$ALL_IMAGES_IDS" | wc -w)" || echo "  Total images: 0"
[ -n "$UNUSED_VOLUMES" ] && echo "  Unused volumes: $(echo "$UNUSED_VOLUMES" | wc -w)" || echo "  Unused volumes: 0"
[ -n "$UNUSED_NETWORKS" ] && echo "  Unused networks: $(echo "$UNUSED_NETWORKS" | wc -w)" || echo "  Unused networks: 0"
if [ "$ALL_IMAGES" = true ]; then
  echo "  Note: --all-images requested (will remove all images subject to filters)"
fi
if [ -n "$TARGET" ]; then
  echo "  Target filter: $TARGET"
  [ -n "$TARGET_IMAGE_IDS" ] && echo "    Matching images: $(echo "$TARGET_IMAGE_IDS" | wc -w)" || echo "    Matching images: 0"
  [ -n "$TARGET_CONTAINER_IDS" ] && echo "    Matching containers: $(echo "$TARGET_CONTAINER_IDS" | wc -w)" || echo "    Matching containers: 0"
fi
echo

if [ "$DRY_RUN" = true ]; then
  log "Dry-run mode: no changes will be made. Inspect the lists above."
  exit 0
fi

# confirmation
if [ "$FORCE" != true ]; then
  printf "Proceed with destructive cleanup? Type 'yes' to continue: "
  read ans || true
  [ "$ans" = "yes" ] || { log "Aborted by user"; exit 0; }
fi

# stop and remove compose stack if present
if [ "$COMPOSE_PRESENT" = true ]; then
  log "Stopping and removing Docker Compose stack (if any)"
  docker compose down --remove-orphans || true
fi

# remove containers
if [ "$REMOVE_CONTAINERS" = true ]; then
  if [ -n "$TARGET" ]; then
    log "Removing containers matching target: $TARGET"
    echo "$TARGET_CONTAINER_IDS" | xargs -r docker rm -f || true
  else
    log "Removing all containers (running + stopped)"
    [ -n "$ALL_CONTAINERS" ] && docker rm -f $ALL_CONTAINERS || true
  fi
else
  # default behavior: remove stopped containers, stop running containers first
  if [ -n "$RUNNING_CONTAINERS" ]; then
    log "Stopping running containers"
    docker stop $RUNNING_CONTAINERS || true
  fi
  if [ -n "$STOPPED_CONTAINERS" ]; then
    log "Removing stopped containers"
    docker rm -f $STOPPED_CONTAINERS || true
  fi
fi

# remove dangling images
if [ -n "$DANGLING_IMAGES" ]; then
  log "Removing dangling images"
  docker rmi -f $DANGLING_IMAGES || true
fi

# remove target images if requested
if [ -n "$TARGET" ]; then
  if [ -n "$TARGET_IMAGE_IDS" ]; then
    log "Removing images matching target: $TARGET"
    echo "$TARGET_IMAGE_IDS" | xargs -r docker rmi -f || true
  fi
fi

# remove all images if requested
if [ "$ALL_IMAGES" = true ]; then
  log "Removing all images"
  [ -n "$ALL_IMAGES_IDS" ] && docker rmi -f $ALL_IMAGES_IDS || true
else
  # aggressive removal of images not used by any container if requested via --all-images implied
  :
fi

# remove volumes/networks if requested
if [ "$REMOVE_VOLUMES" = true ]; then
  if [ -n "$UNUSED_VOLUMES" ]; then
    log "Removing unused volumes"
    docker volume rm $UNUSED_VOLUMES || true
  else
    log "No unused volumes found"
  fi
fi

if [ "$REMOVE_NETWORKS" = true ]; then
  if [ -n "$UNUSED_NETWORKS" ]; then
    log "Removing unused networks"
    docker network rm $UNUSED_NETWORKS || true
  else
    log "No unused networks found"
  fi
fi

# final system prune (only if volumes/networks requested or all-images)
if [ "$REMOVE_VOLUMES" = true ] || [ "$REMOVE_NETWORKS" = true ] || [ "$ALL_IMAGES" = true ]; then
  log "Running docker system prune --volumes -f"
  docker system prune --volumes -f || true
else
  log "Running docker system prune -f (no volumes)"
  docker system prune -f || true
fi

# clear build cache (experimental)
log "Clearing build cache (docker builder prune -f)"
docker builder prune -f || true

log "Final docker system df"
docker system df || true

log "Cleanup finished"
SH
sed -i 's/\r$//' scripts/prune_remove_all.sh
chmod +x scripts/prune_remove_all.sh
