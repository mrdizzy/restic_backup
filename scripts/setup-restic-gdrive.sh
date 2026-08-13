#!/usr/bin/env bash
# setup-restic-gdrive.sh — one-time VPS bootstrap for Restic → Google Drive backups.
#
# Preferred (convention over configuration — usually only APP_NAME in the conf):
#
#   sudo bash scripts/setup-restic-gdrive.sh --config /path/to/myapp-restic.conf --init-repo
#
# Values already set in the environment override the config file (advanced/CI).
#
# Required: APP_NAME
# Conventions when unset:
#   APP_ROOT=/var/www/<APP_NAME>
#   GDRIVE_REPO=VPS-Backups/<APP_NAME>-restic
#   RESTIC_TAG=<APP_NAME>
#   DATA_DIR=<APP_ROOT>/data
#   SQLITE_DB=<DATA_DIR>/app.sqlite
#   ENV_FILE= first existing of <APP_ROOT>/server/.env then <APP_ROOT>/.env
#
# Env-only (not in the example conf):
#   SCRIPT_SOURCE    path to backup-generic.sh
#   RESTORE_SOURCE   path to restore-generic.sh
#   FORGET_SOURCE    path to forget-generic.sh
#   SKIP_APT=1       skip package install
#   SKIP_SYSTEMD=1   skip writing systemd units
#   INIT_REPO=1      same as --init-repo

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_CONFIG=""
CLI_INIT_REPO=0

usage() {
  cat <<EOF
Usage: sudo bash $0 --config /path/to/app-restic.conf [--init-repo]

  --config FILE   Load APP_NAME (and optional overrides) from FILE
  --init-repo     Initialize a new empty Restic repository (first-time only)
  -h, --help      Show this help

See scripts/restic-gdrive.example.conf and docs/vps-restic-gdrive-backup.md.
Also installs restore and weekly forget/prune helpers.
Environment variables with the same names override the config file.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)
      SETUP_CONFIG="${2:-}"
      if [[ -z "$SETUP_CONFIG" ]]; then
        echo "--config requires a file path." >&2
        exit 1
      fi
      shift 2
      ;;
    --config=*)
      SETUP_CONFIG="${1#*=}"
      shift
      ;;
    --init-repo)
      CLI_INIT_REPO=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# Keys that may appear in the operator config / environment.
CONFIG_KEYS=(
  APP_NAME
  APP_ROOT
  GDRIVE_REPO
  RESTIC_TAG
  DATA_DIR
  SQLITE_DB
  ENV_FILE
  SCRIPT_SOURCE
  RESTORE_SOURCE
  FORGET_SOURCE
  SKIP_APT
  SKIP_SYSTEMD
  INIT_REPO
)

load_operator_config() {
  local conf_path="$1"
  local -a preserved=()
  local key

  if [[ ! -f "$conf_path" ]]; then
    echo "Config file not found: ${conf_path}" >&2
    exit 1
  fi

  for key in "${CONFIG_KEYS[@]}"; do
    if [[ -n "${!key+x}" ]]; then
      preserved+=("${key}=${!key}")
    fi
  done

  echo "==> Loading operator config: ${conf_path}"
  set -a
  # shellcheck disable=SC1090
  source "$conf_path"
  set +a

  # Environment wins over file (advanced / CI).
  local item
  for item in "${preserved[@]}"; do
    export "$item"
  done
}

if [[ -n "$SETUP_CONFIG" ]]; then
  load_operator_config "$SETUP_CONFIG"
fi

if [[ "$CLI_INIT_REPO" == "1" ]]; then
  INIT_REPO=1
fi

if [[ "${EUID:-}" -ne 0 ]]; then
  echo "Run this script as root (sudo bash $0 --config …)." >&2
  exit 1
fi

if [[ -z "${APP_NAME:-}" ]]; then
  echo "APP_NAME is required. Pass --config FILE or export APP_NAME." >&2
  echo "Copy scripts/restic-gdrive.example.conf and edit it." >&2
  exit 1
fi

# Sanitize for paths and systemd unit names (alphanumeric, dash, underscore).
if [[ ! "$APP_NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "APP_NAME must match [a-zA-Z0-9_-]+." >&2
  exit 1
fi

APP_ROOT="${APP_ROOT:-/var/www/${APP_NAME}}"
GDRIVE_REPO="${GDRIVE_REPO:-VPS-Backups/${APP_NAME}-restic}"
RESTIC_TAG="${RESTIC_TAG:-$APP_NAME}"
DATA_DIR="${DATA_DIR:-${APP_ROOT}/data}"
SQLITE_DB="${SQLITE_DB:-${DATA_DIR}/app.sqlite}"

if [[ -z "${ENV_FILE+x}" ]]; then
  if [[ -f "${APP_ROOT}/server/.env" ]]; then
    ENV_FILE="${APP_ROOT}/server/.env"
  elif [[ -f "${APP_ROOT}/.env" ]]; then
    ENV_FILE="${APP_ROOT}/.env"
  else
    ENV_FILE=""
  fi
fi

CONFIG_DIR="/etc/${APP_NAME}-backup"
STAGE_DIR="/var/lib/${APP_NAME}-backup/stage"
PASSWORD_FILE="${CONFIG_DIR}/restic-password"
ENV_OUT="${CONFIG_DIR}/restic.env"
RCLONE_CONF="${CONFIG_DIR}/rclone.conf"
BACKUP_INSTALL="/usr/local/sbin/${APP_NAME}-backup"
RESTORE_INSTALL="/usr/local/sbin/${APP_NAME}-restore"
FORGET_INSTALL="/usr/local/sbin/${APP_NAME}-forget"
SCRIPT_SOURCE="${SCRIPT_SOURCE:-${SCRIPT_DIR}/backup-generic.sh}"
RESTORE_SOURCE="${RESTORE_SOURCE:-${SCRIPT_DIR}/restore-generic.sh}"
FORGET_SOURCE="${FORGET_SOURCE:-${SCRIPT_DIR}/forget-generic.sh}"
SERVICE_NAME="${APP_NAME}-backup.service"
TIMER_NAME="${APP_NAME}-backup.timer"
FORGET_SERVICE_NAME="${APP_NAME}-forget.service"
FORGET_TIMER_NAME="${APP_NAME}-forget.timer"

echo "==> App: ${APP_NAME}"
echo "    App root: ${APP_ROOT}"
echo "    Data dir: ${DATA_DIR}"
echo "    Config:   ${CONFIG_DIR}"
echo "    Stage:    ${STAGE_DIR}"
echo "    Repo:     rclone:gdrive:${GDRIVE_REPO}"
echo "    Tag:      ${RESTIC_TAG}"
echo "    SQLite:   ${SQLITE_DB}"
echo "    Env file: ${ENV_FILE:-"(none)"}"
echo ""

if [[ "${SKIP_APT:-0}" != "1" ]]; then
  echo "==> Installing packages..."
  apt-get update
  apt-get install -y restic rclone openssl sqlite3
  restic version
  rclone version
fi

echo "==> Creating protected directories..."
install -d -m 700 "$CONFIG_DIR" "$STAGE_DIR"

if [[ ! -f "$PASSWORD_FILE" ]]; then
  echo "==> Generating Restic password (save a copy OFF the VPS)..."
  umask 077
  openssl rand -base64 48 > "$PASSWORD_FILE"
  chmod 600 "$PASSWORD_FILE"
  echo ""
  echo "---- RESTIC PASSWORD (store in a password manager) ----"
  cat "$PASSWORD_FILE"
  echo "-------------------------------------------------------"
  echo ""
else
  echo "==> Keeping existing password file: ${PASSWORD_FILE}"
  chmod 600 "$PASSWORD_FILE"
fi

echo "==> Writing ${ENV_OUT}..."
umask 077
cat > "$ENV_OUT" <<EOF
RESTIC_REPOSITORY=rclone:gdrive:${GDRIVE_REPO}
RESTIC_PASSWORD_FILE=${PASSWORD_FILE}
RCLONE_CONFIG=${RCLONE_CONF}

BACKUP_STAGING_DIR=${STAGE_DIR}
RESTIC_TAG=${RESTIC_TAG}
DATA_DIR=${DATA_DIR}
SQLITE_DB=${SQLITE_DB}
EOF

if [[ -n "${ENV_FILE:-}" ]]; then
  printf 'ENV_FILE=%s\n' "$ENV_FILE" >> "$ENV_OUT"
fi

chmod 600 "$ENV_OUT"
chown root:root "$ENV_OUT" "$PASSWORD_FILE"

for src_label in \
  "backup:${SCRIPT_SOURCE}" \
  "restore:${RESTORE_SOURCE}" \
  "forget:${FORGET_SOURCE}"
do
  label="${src_label%%:*}"
  src_path="${src_label#*:}"
  if [[ ! -f "$src_path" ]]; then
    echo "${label} script not found: ${src_path}" >&2
    echo "Set SCRIPT_SOURCE / RESTORE_SOURCE / FORGET_SOURCE if needed." >&2
    exit 1
  fi
done

echo "==> Installing scripts..."
install -m 700 "$SCRIPT_SOURCE" "$BACKUP_INSTALL"
install -m 700 "$RESTORE_SOURCE" "$RESTORE_INSTALL"
install -m 700 "$FORGET_SOURCE" "$FORGET_INSTALL"
echo "    ${BACKUP_INSTALL}"
echo "    ${RESTORE_INSTALL}"
echo "    ${FORGET_INSTALL}"

if [[ "${SKIP_SYSTEMD:-0}" != "1" ]]; then
  echo "==> Writing systemd units..."
  cat > "/etc/systemd/system/${SERVICE_NAME}" <<EOF
[Unit]
Description=Back up ${APP_NAME} with Restic to Google Drive
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
EnvironmentFile=${ENV_OUT}
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=${BACKUP_INSTALL}
UMask=0077
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
EOF

  cat > "/etc/systemd/system/${TIMER_NAME}" <<EOF
[Unit]
Description=Run ${APP_NAME} Restic backup hourly

[Timer]
OnCalendar=hourly
Persistent=true
RandomizedDelaySec=5m

[Install]
WantedBy=timers.target
EOF

  cat > "/etc/systemd/system/${FORGET_SERVICE_NAME}" <<EOF
[Unit]
Description=Apply Restic retention for ${APP_NAME} (forget + prune)
Wants=network-online.target
After=network-online.target
Conflicts=${SERVICE_NAME}

[Service]
Type=oneshot
EnvironmentFile=${ENV_OUT}
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=${FORGET_INSTALL}
UMask=0077
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
EOF

  cat > "/etc/systemd/system/${FORGET_TIMER_NAME}" <<EOF
[Unit]
Description=Run ${APP_NAME} Restic forget/prune weekly

[Timer]
OnCalendar=weekly
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  echo "    Wrote ${SERVICE_NAME} and ${TIMER_NAME}"
  echo "    Wrote ${FORGET_SERVICE_NAME} and ${FORGET_TIMER_NAME}"
  echo "    Enable later with:"
  echo "      systemctl enable --now ${TIMER_NAME}"
  echo "      systemctl enable --now ${FORGET_TIMER_NAME}"
fi

echo ""
echo "==> rclone Google Drive configuration (interactive)"
echo ""
if [[ -f "$RCLONE_CONF" ]]; then
  echo "Found existing ${RCLONE_CONF}"
  chmod 600 "$RCLONE_CONF"
  echo "Testing remote..."
  if rclone lsd gdrive: --config "$RCLONE_CONF"; then
    echo "rclone remote OK."
  else
    echo "Existing config failed a listing test. Re-run:"
    echo "  rclone config --config ${RCLONE_CONF}"
    exit 1
  fi
else
  echo "No rclone.conf yet. Create remote name 'gdrive' (storage: drive)."
  echo "On a headless VPS, decline auto-config and authorize from a desktop:"
  echo "  See docs/vps-restic-gdrive-backup.md section 6."
  echo ""
  echo "Starting: rclone config --config ${RCLONE_CONF}"
  echo ""
  rclone config --config "$RCLONE_CONF"
  chmod 600 "$RCLONE_CONF"
  chown root:root "$RCLONE_CONF"

  echo "Testing remote..."
  rclone lsd gdrive: --config "$RCLONE_CONF"
fi

echo ""
echo "==> Loading restic.env and checking repository..."
set -a
# shellcheck disable=SC1090
source "$ENV_OUT"
set +a

if restic snapshots >/dev/null 2>&1; then
  echo "Existing repository reachable. Snapshot listing:"
  restic snapshots
elif [[ "${INIT_REPO:-0}" == "1" ]]; then
  echo "Initializing new repository at ${RESTIC_REPOSITORY}..."
  restic init
else
  echo "Repository not initialized or not reachable yet."
  echo "When rclone is ready and the Drive folder is empty, re-run with --init-repo:"
  echo "  sudo bash $0 --config ${SETUP_CONFIG:-/path/to/app-restic.conf} --init-repo"
  echo "Or: set -a; source ${ENV_OUT}; set +a; restic init"
  echo "If reconnecting an existing repo, restore the original password and rclone.conf,"
  echo "then: restic snapshots"
fi

echo ""
echo "==> Setup finished."
echo "Edit hooks if needed: ${BACKUP_INSTALL}"
echo "Runtime config:      ${ENV_OUT}"
echo "Manual backup:       ${BACKUP_INSTALL}"
echo "Manual restore:      ${RESTORE_INSTALL}"
echo "Manual forget:       ${FORGET_INSTALL}"
echo "Enable hourly backup: systemctl enable --now ${TIMER_NAME}"
echo "Enable weekly forget: systemctl enable --now ${FORGET_TIMER_NAME}"
echo "Guide:               docs/vps-restic-gdrive-backup.md"
echo "Runbook:             docs/backup-and-restore-runbook.md"
