# Sourced by deploy.sh and deploy-puzzles.sh (not executed directly).

SSH_KEY="${SSH_KEY:-$HOME/Downloads/stepwords.pem}"
SERVER_HOST="${SERVER_HOST:-ubuntu@44.220.51.250}"
REMOTE_ROOT="${REMOTE_ROOT:-/var/www/stepwords}"
REMOTE_DIST="${REMOTE_ROOT}/dist"

deploy_info() { echo -e "\033[1;34m$*\033[0m"; }
deploy_warn() { echo -e "\033[1;33m$*\033[0m"; }
deploy_err()  { echo -e "\033[1;31m$*\033[0m"; }

deploy_check_ssh_key() {
  if [[ ! -f "$SSH_KEY" ]]; then
    deploy_err "SSH key not found: $SSH_KEY (set SSH_KEY=... to override)"
    exit 1
  fi
}

deploy_ssh() {
  ssh -i "$SSH_KEY" -o BatchMode=yes -o ConnectTimeout=15 "$SERVER_HOST" "$@"
}

deploy_rsync() {
  rsync -avz -e "ssh -i ${SSH_KEY} -o BatchMode=yes" "$@"
}