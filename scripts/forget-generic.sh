#!/usr/bin/env bash
# forget-generic.sh — apply Restic retention and prune (weekly; not hourly).
#
# Expected environment (usually from EnvironmentFile=/etc/<app>-backup/restic.env):
#
#   RESTIC_REPOSITORY          required
#   RESTIC_PASSWORD_FILE       or RESTIC_PASSWORD
#   RCLONE_CONFIG              when using the rclone backend
#   RESTIC_TAG                 snapshot tag (default: app-backup)
#
# Optional retention overrides (defaults match the guide):
#
#   KEEP_HOURLY                default: 48
#   KEEP_DAILY                 default: 30
#   KEEP_WEEKLY                default: 12
#   KEEP_MONTHLY               default: 12
#
# Set DRY_RUN=1 to preview without changing the repository.

set -euo pipefail

umask 077

die() {
  echo "forget-generic: $*" >&2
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
RESTIC_BIN="${RESTIC_BIN:-restic}"
KEEP_HOURLY="${KEEP_HOURLY:-48}"
KEEP_DAILY="${KEEP_DAILY:-30}"
KEEP_WEEKLY="${KEEP_WEEKLY:-12}"
KEEP_MONTHLY="${KEEP_MONTHLY:-12}"

command -v "$RESTIC_BIN" >/dev/null 2>&1 || die "restic not found on PATH (RESTIC_BIN=${RESTIC_BIN})."

forget_args=(
  forget
  --tag "$TAG"
  --keep-hourly "$KEEP_HOURLY"
  --keep-daily "$KEEP_DAILY"
  --keep-weekly "$KEEP_WEEKLY"
  --keep-monthly "$KEEP_MONTHLY"
  --prune
)

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  forget_args+=(--dry-run)
  echo "DRY_RUN=1 — preview only; repository will not change."
fi

echo "Repository: ${RESTIC_REPOSITORY}"
echo "Tag:        ${TAG}"
echo "Policy:     hourly=${KEEP_HOURLY} daily=${KEEP_DAILY} weekly=${KEEP_WEEKLY} monthly=${KEEP_MONTHLY}"
echo ""

"$RESTIC_BIN" "${forget_args[@]}"

echo ""
echo "Running restic check..."
"$RESTIC_BIN" check

echo ""
echo "Forget/prune finished."
echo "After large prunes, empty Google Drive Trash if Drive is retaining deleted objects."
