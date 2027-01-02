#!/usr/bin/env bash
set -euo pipefail

# =============================================================
# Push puzzle JSON only (no Vite build) — usual day-to-day deploy
#
#   npm run deploy:puzzles
#
# Copies public/puzzles, public/quick, public/other, and packs.json
# to ${REMOTE_ROOT}/dist/ on the server (what nginx serves).
# =============================================================

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"
# shellcheck source=deploy-common.sh
source "$ROOT_DIR/deploy-common.sh"

DELETE_EXTRA=false

usage() {
  sed -n '4,11p' "$0" | sed 's/^# \{0,1\}//'
  echo ""
  echo "Flags:"
  echo "  --delete    Remove puzzle files on server that are not in this repo"
  echo "  -h, --help  Show this help"
}

for arg in "$@"; do
  case "$arg" in
    --delete) DELETE_EXTRA=true ;;
    -h|--help) usage; exit 0 ;;
    *) deploy_err "Unknown flag: $arg"; usage; exit 1 ;;
  esac
done

deploy_check_ssh_key

RSYNC_DELETE=()
if [[ "$DELETE_EXTRA" == "true" ]]; then
  RSYNC_DELETE=(--delete)
  deploy_warn "Using --delete: server puzzle files not in public/ will be removed"
fi

sync_dir() {
  local name="$1"
  local src="$ROOT_DIR/public/$name"
  if [[ ! -d "$src" ]]; then
    deploy_warn "Skip $name (missing $src)"
    return
  fi
  deploy_info "Sync public/$name/ → ${REMOTE_DIST}/$name/"
  deploy_rsync "${RSYNC_DELETE[@]}" "$src/" "${SERVER_HOST}:${REMOTE_DIST}/$name/"
}

sync_dir puzzles
sync_dir quick
sync_dir other

if [[ -f public/packs.json ]]; then
  deploy_info "Sync public/packs.json"
  deploy_rsync public/packs.json "${SERVER_HOST}:${REMOTE_DIST}/packs.json"
fi

deploy_info "Puzzle deploy complete (${SERVER_HOST})."