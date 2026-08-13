#!/usr/bin/env bash
# backup-generic.sh — recurring Restic backup for a VPS web app (Google Drive via rclone).
#
# Expected environment (usually from EnvironmentFile=/etc/<app>-backup/restic.env):
#
#   RESTIC_REPOSITORY          required (e.g. rclone:gdrive:VPS-Backups/myapp-restic)
#   RESTIC_PASSWORD_FILE       or RESTIC_PASSWORD
#   RCLONE_CONFIG              path to rclone.conf when using the rclone backend
#   BACKUP_STAGING_DIR         staging directory for DB dumps / .env (required)
#   RESTIC_TAG                 snapshot tag (default: app-backup)
#
# Optional (missing paths are skipped with a warning):
#
#   DATA_DIR                   app data directory (db + uploads + other files)
#   SQLITE_DB                  live SQLite file (default: <DATA_DIR>/app.sqlite)
#   ENV_FILE                   secrets file to copy into staging
#
# Behaviour:
#   - Consistent SQLite dump into staging (not the live DB file)
#   - Entire DATA_DIR, excluding live app.sqlite and -wal/-shm/-journal sidecars
#   - ENV_FILE copied into staging as .env
#
# MySQL / Postgres: uncomment and adjust the stubs in the "Database hooks" section.
#
# Do not run restic forget --prune from this script on every hourly backup.

set -euo pipefail

umask 077

die() {
  echo "backup-generic: $*" >&2
  exit 1
}

warn() {
  echo "backup-generic: warning: $*" >&2
}

if [[ -z "${RESTIC_REPOSITORY:-}" ]]; then
  die "RESTIC_REPOSITORY is required."
fi

if [[ -z "${RESTIC_PASSWORD:-}" && -z "${RESTIC_PASSWORD_FILE:-}" ]]; then
  die "Set RESTIC_PASSWORD or RESTIC_PASSWORD_FILE."
fi

if [[ -n "${RESTIC_PASSWORD_FILE:-}" && ! -f "$RESTIC_PASSWORD_FILE" ]]; then
  die "Restic password file not found: ${RESTIC_PASSWORD_FILE}"
fi

STAGE="${BACKUP_STAGING_DIR:-}"
[[ -n "$STAGE" ]] || die "BACKUP_STAGING_DIR is required."

case "$STAGE" in
  / | /. ) die "BACKUP_STAGING_DIR must not be the filesystem root." ;;
esac

TAG="${RESTIC_TAG:-app-backup}"
RESTIC_BIN="${RESTIC_BIN:-restic}"

command -v "$RESTIC_BIN" >/dev/null 2>&1 || die "restic not found on PATH (RESTIC_BIN=${RESTIC_BIN})."

"$RESTIC_BIN" version >/dev/null

if [[ -n "${DATA_DIR:-}" && -z "${SQLITE_DB:-}" ]]; then
  SQLITE_DB="${DATA_DIR}/app.sqlite"
fi

echo "Repository: ${RESTIC_REPOSITORY}"
echo "Tag:        ${TAG}"
echo "Staging:    ${STAGE}"
echo "Data dir:   ${DATA_DIR:-"(none)"}"
echo "SQLite:     ${SQLITE_DB:-"(none)"}"
echo ""

mkdir -p "$STAGE"
chmod 700 "$STAGE"

find "$STAGE" -mindepth 1 -maxdepth 1 -exec rm -rf {} +

staged_any=0
data_included=0

# ---------------------------------------------------------------------------
# Database / secrets hooks
# ---------------------------------------------------------------------------

if [[ -n "${SQLITE_DB:-}" ]]; then
  if [[ ! -f "$SQLITE_DB" ]]; then
    warn "SQLITE_DB not found (${SQLITE_DB}); skipping dump."
  else
    command -v sqlite3 >/dev/null 2>&1 || die "sqlite3 is required for SQLITE_DB backups."
    STAGE_DB="${STAGE}/app.sqlite"
    echo "Creating consistent SQLite snapshot from ${SQLITE_DB}..."
    sqlite3 "$SQLITE_DB" ".backup '${STAGE_DB}'"
    chmod 600 "$STAGE_DB"
    journal_mode="$(sqlite3 "$STAGE_DB" 'PRAGMA journal_mode=DELETE;')"
    if [[ "${journal_mode,,}" != "delete" ]]; then
      die "Could not set snapshot journal_mode to DELETE (got: ${journal_mode})."
    fi
    check_result="$(sqlite3 "$STAGE_DB" 'PRAGMA quick_check;')"
    if [[ "$check_result" != "ok" ]]; then
      die "SQLite quick_check failed: ${check_result}"
    fi
    rm -f "${STAGE_DB}-wal" "${STAGE_DB}-shm" "${STAGE_DB}-journal"
    echo "SQLite snapshot OK (staged dump; live DB under DATA_DIR is excluded)."
    staged_any=1
  fi
fi

# MySQL / MariaDB (uncomment and set credentials carefully — prefer a defaults-extra-file)
# mysqldump --single-transaction --routines --triggers \
#   -u backup_user -p'...' app_database > "${STAGE}/db.sql"
# chmod 600 "${STAGE}/db.sql"

# PostgreSQL (uncomment)
# pg_dump -Fc -f "${STAGE}/db.dump" "$DATABASE_URL"
# chmod 600 "${STAGE}/db.dump"

if [[ -n "${ENV_FILE:-}" ]]; then
  if [[ -f "$ENV_FILE" ]]; then
    cp -a "$ENV_FILE" "${STAGE}/.env"
    chmod 600 "${STAGE}/.env"
    echo "Included ${ENV_FILE}"
    staged_any=1
  else
    warn "ENV_FILE not found (${ENV_FILE}); skipping."
  fi
fi

# ---------------------------------------------------------------------------
# Restic backup: staging + full DATA_DIR (exclude live SQLite files)
# ---------------------------------------------------------------------------

backup_args=(backup --tag "$TAG" "$STAGE")

if [[ -n "${DATA_DIR:-}" ]]; then
  if [[ ! -d "$DATA_DIR" ]]; then
    warn "DATA_DIR not found (${DATA_DIR}); skipping."
  else
    case "$DATA_DIR" in
      / | /. ) die "DATA_DIR must not be the filesystem root." ;;
    esac

    db_name="app.sqlite"
    if [[ -n "${SQLITE_DB:-}" ]]; then
      db_name="$(basename "$SQLITE_DB")"
    fi

    backup_args+=(
      --exclude "${DATA_DIR}/${db_name}"
      --exclude "${DATA_DIR}/${db_name}-wal"
      --exclude "${DATA_DIR}/${db_name}-shm"
      --exclude "${DATA_DIR}/${db_name}-journal"
      "$DATA_DIR"
    )
    data_included=1
    echo "Including DATA_DIR ${DATA_DIR} (excluding live ${db_name} and sidecars)."
  fi
fi

if [[ "$staged_any" -eq 0 && "$data_included" -eq 0 ]]; then
  die "Nothing to back up. Check DATA_DIR, SQLITE_DB, and ENV_FILE."
fi

echo ""
echo "Starting Restic backup..."
"$RESTIC_BIN" "${backup_args[@]}"

echo ""
echo "Backup finished successfully."
echo "List snapshots: ${RESTIC_BIN} snapshots --tag ${TAG}"
echo "List files:     ${RESTIC_BIN} ls latest --tag ${TAG}"
