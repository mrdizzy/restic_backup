#!/usr/bin/env bash
# restore-generic.sh — restore the latest tagged Restic snapshot to a temp directory.
#
# Expected environment (usually from EnvironmentFile=/etc/<app>-backup/restic.env):
#
#   RESTIC_REPOSITORY          required
#   RESTIC_PASSWORD_FILE       or RESTIC_PASSWORD
#   RCLONE_CONFIG              when using the rclone backend
#   RESTIC_TAG                 snapshot tag (default: app-backup)
#
# Optional:
#
#   RESTORE_ROOT               target directory (default: /var/tmp/<tag>-restore)
#   RESTORE_SNAPSHOT           snapshot id or "latest" (default: latest)
#
# This script never writes over the live app. Inspect the restore, stop the app,
# then copy files into place manually. See docs/backup-and-restore-runbook.md.

set -euo pipefail

umask 077

die() {
  echo "restore-generic: $*" >&2
  exit 1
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

TAG="${RESTIC_TAG:-app-backup}"
SNAPSHOT="${RESTORE_SNAPSHOT:-latest}"
RESTIC_BIN="${RESTIC_BIN:-restic}"
RESTORE_ROOT="${RESTORE_ROOT:-/var/tmp/${TAG}-restore}"

command -v "$RESTIC_BIN" >/dev/null 2>&1 || die "restic not found on PATH (RESTIC_BIN=${RESTIC_BIN})."

case "$RESTORE_ROOT" in
  / | /. ) die "RESTORE_ROOT must not be the filesystem root." ;;
esac

echo "Repository: ${RESTIC_REPOSITORY}"
echo "Tag:        ${TAG}"
echo "Snapshot:   ${SNAPSHOT}"
echo "Target:     ${RESTORE_ROOT}"
echo ""

if [[ -e "$RESTORE_ROOT" ]]; then
  die "RESTORE_ROOT already exists: ${RESTORE_ROOT}. Remove it or set a different RESTORE_ROOT."
fi

mkdir -p "$RESTORE_ROOT"
chmod 700 "$RESTORE_ROOT"

echo "Restoring snapshot ${SNAPSHOT} (tag ${TAG})..."
"$RESTIC_BIN" restore "$SNAPSHOT" --tag "$TAG" --target "$RESTORE_ROOT"

echo ""
echo "Restore finished."
echo ""
echo "Inspect under: ${RESTORE_ROOT}"
echo "  - Staging dump/env: look for the BACKUP_STAGING_DIR path inside the target"
echo "  - DATA_DIR tree:    original absolute paths under the target"
echo ""
echo "Next steps (do not overwrite live data blindly):"
echo "  1. Compare restored files with the live app."
echo "  2. Stop the app service."
echo "  3. Keep a rollback copy of live data / DB / .env."
echo "  4. Install restored files, start the app, verify."
echo ""
echo "List snapshots: ${RESTIC_BIN} snapshots --tag ${TAG}"
echo "Guide:          docs/backup-and-restore-runbook.md"
