#!/usr/bin/env bash
set -euo pipefail

# =============================================================
# Stepwords deploy: build locally, rsync dist/ + api/ to server
#
#   npm run deploy:puzzles    # puzzle JSON only (usual daily deploy)
#   npm run deploy            # merge word list (if sources exist), build, sync
#   npm run sync              # rsync full dist + api (skip build)
#   npm run build:sync        # build + sync (no merge)
#
# First-time / nginx setup:  APPLY_SERVER_SETUP=true npm run deploy
# =============================================================

# ----- SSH / server (override with env vars) -----
SSH_KEY="${SSH_KEY:-$HOME/Downloads/stepwords.pem}"
SERVER_HOST="${SERVER_HOST:-ubuntu@44.220.51.250}"
DOMAIN="${DOMAIN:-stepwords.xyz}"
REMOTE_ROOT="${REMOTE_ROOT:-/var/www/stepwords}"

APPLY_SERVER_SETUP="${APPLY_SERVER_SETUP:-false}"
NGINX_CONF_NAME="${NGINX_CONF_NAME:-stepwords.conf}"
MERGE_WORDLIST="${MERGE_WORDLIST:-true}"
RUN_NPM_CI="${RUN_NPM_CI:-false}"

DO_BUILD=true
DO_SYNC=true

info() { echo -e "\033[1;34m$*\033[0m"; }
warn() { echo -e "\033[1;33m$*\033[0m"; }
err()  { echo -e "\033[1;31m$*\033[0m"; }

usage() {
  sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
  echo ""
  echo "Flags:"
  echo "  --sync-only     Skip merge and build; only rsync"
  echo "  --no-sync       Build (and merge) but do not rsync"
  echo "  --no-merge      Skip merge-wordlists.mjs"
  echo "  --npm-ci        Run npm ci before build"
  echo "  -h, --help      Show this help"
}

for arg in "$@"; do
  case "$arg" in
    --sync-only) DO_BUILD=false; MERGE_WORDLIST=false ;;
    --no-sync) DO_SYNC=false ;;
    --no-merge) MERGE_WORDLIST=false ;;
    --npm-ci) RUN_NPM_CI=true ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unknown flag: $arg"; usage; exit 1 ;;
  esac
done

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT_DIR"

if [[ ! -f "$SSH_KEY" ]]; then
  err "SSH key not found: $SSH_KEY (set SSH_KEY=... to override)"
  exit 1
fi

SSH_OPTS=(-i "$SSH_KEY" -o BatchMode=yes -o ConnectTimeout=15)
RSYNC_SSH=(ssh "${SSH_OPTS[@]}")

ssh_cmd() { ssh "${SSH_OPTS[@]}" "$SERVER_HOST" "$@"; }
rsync_cmd() { rsync -avz -e "ssh -i ${SSH_KEY} -o BatchMode=yes" "$@"; }

detect_nginx_layout() {
  if ssh_cmd 'grep -q sites-enabled /etc/nginx/nginx.conf 2>/dev/null && [ -d /etc/nginx/sites-available ]'; then
    echo "/etc/nginx/sites-available"
  else
    echo "/etc/nginx/conf.d"
  fi
}

detect_php_fpm_socket() {
  ssh_cmd '(
    for s in \
      /run/php/php8.3-fpm.sock \
      /run/php/php8.2-fpm.sock \
      /run/php/php8.1-fpm.sock \
      /run/php/php7.4-fpm.sock \
      /run/php-fpm/www.sock; do
      if [ -S "$s" ]; then echo "$s"; exit 0; fi;
    done;
    echo "127.0.0.1:9000";
  )'
}

fastcgi_pass_line() {
  local target="$1"
  if [[ "$target" == *:* && "$target" != /* ]]; then
    echo "fastcgi_pass ${target};"
  else
    echo "fastcgi_pass unix:${target};"
  fi
}

maybe_install_php_fpm() {
  ssh_cmd 'set -e; \
    if ! command -v php >/dev/null 2>&1; then \
      if command -v apt-get >/dev/null 2>&1; then \
        sudo apt-get update && sudo apt-get install -y php-fpm php-cli curl; \
      elif command -v yum >/dev/null 2>&1; then \
        sudo yum install -y php-fpm php-cli curl || sudo dnf install -y php-fpm php-cli curl; \
      else \
        echo "Unknown package manager; install PHP-FPM manually"; \
      fi; \
    fi; \
    (sudo systemctl enable --now php8.3-fpm || true); \
    (sudo systemctl enable --now php8.2-fpm || true); \
    (sudo systemctl enable --now php8.1-fpm || true); \
    (sudo systemctl enable --now php-fpm || true);'
}

write_nginx_config() {
  local nginx_dir="$1"
  local fpm_target="$2"
  local fastcgi_pass
  fastcgi_pass="$(fastcgi_pass_line "$fpm_target")"

  info "Writing Nginx config to $nginx_dir/$NGINX_CONF_NAME"
  ssh_cmd "sudo tee $nginx_dir/$NGINX_CONF_NAME >/dev/null" <<EOF
server {
    server_name ${DOMAIN} www.${DOMAIN};

    root ${REMOTE_ROOT}/dist;
    index index.html;

    location = /favicon.ico {
        default_type image/png;
        try_files /favicon.ico /icon-48.png =404;
    }

    location / {
        try_files \$uri \$uri/ /index.html;
    }

    location ^~ /api/ {
        alias ${REMOTE_ROOT}/api/;
        index submit-puzzle.php;

        location ~ \.php$ {
            include fastcgi_params;
            fastcgi_param SCRIPT_FILENAME \$request_filename;
            ${fastcgi_pass}
        }
    }

    listen 80;
}
EOF

  if [[ "$nginx_dir" == "/etc/nginx/sites-available" ]]; then
    ssh_cmd "sudo ln -sf $nginx_dir/$NGINX_CONF_NAME /etc/nginx/sites-enabled/$NGINX_CONF_NAME"
  fi
}

if [[ "$MERGE_WORDLIST" == "true" ]]; then
  info "[merge] Word lists → public/wordList.txt"
  if node scripts/merge-wordlists.mjs; then
    :
  else
    warn "Word list merge failed (missing Downloads files?); continuing with existing public/wordList.txt"
  fi
fi

if [[ "$DO_BUILD" == "true" ]]; then
  if [[ "$RUN_NPM_CI" == "true" ]]; then
    info "[build] npm ci"
    npm ci
  fi
  info "[build] npm run build"
  npm run build
fi

if [[ ! -d dist ]]; then
  err "dist/ missing — run build first or omit --sync-only"
  exit 1
fi

if [[ "$DO_SYNC" == "true" ]]; then
  info "[sync] dist/ → ${SERVER_HOST}:${REMOTE_ROOT}/dist/"
  rsync_cmd --delete dist/ "${SERVER_HOST}:${REMOTE_ROOT}/dist/"

  info "[sync] api/ → ${SERVER_HOST}:${REMOTE_ROOT}/api/"
  # Do not delete server-only runtime data or local secrets
  rsync_cmd \
    --exclude 'submissions/' \
    --exclude 'ratings/' \
    --exclude 'admin-config.php' \
    --exclude 'openai-config.php' \
    --exclude '.DS_Store' \
    api/ "${SERVER_HOST}:${REMOTE_ROOT}/api/"

  info "[sync] API permissions"
  ssh_cmd "sudo mkdir -p ${REMOTE_ROOT}/api/submissions ${REMOTE_ROOT}/api/ratings && \
    (sudo chown -R www-data:www-data ${REMOTE_ROOT}/api || sudo chown -R nginx:nginx ${REMOTE_ROOT}/api) && \
    sudo find ${REMOTE_ROOT}/api -type d -exec chmod 755 {} \; && \
    sudo find ${REMOTE_ROOT}/api -type f -exec chmod 644 {} \;"
fi

if [[ "$APPLY_SERVER_SETUP" == "true" ]]; then
  info "[setup] PHP-FPM"
  maybe_install_php_fpm
  FPM_SOCKET="$(detect_php_fpm_socket)"
  warn "Using PHP-FPM at: $FPM_SOCKET"
  NGINX_DIR="$(detect_nginx_layout)"
  write_nginx_config "$NGINX_DIR" "$FPM_SOCKET"
fi

if [[ "$DO_SYNC" == "true" ]]; then
  info "[sync] Reload nginx"
  ssh_cmd "sudo nginx -t && sudo systemctl reload nginx" || warn "nginx reload failed (check sudo / config)"

  info "[verify] API health (expect 405 on GET)"
  ssh_cmd "curl -sk -o /dev/null -w '%{http_code}\n' https://${DOMAIN}/api/submit-puzzle.php" || true
fi

info "Done (${SERVER_HOST}:${REMOTE_ROOT})."