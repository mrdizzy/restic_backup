# Backup and restore runbook

Operational checklist for apps backed up with this toolkit (Restic → Google Drive via rclone).

**Target layout:** a Node-based React/Vite app deployed under `/var/www/<APP_NAME>` (or `APP_ROOT`), with durable state in `<APP_ROOT>/data` (SQLite + uploads) and secrets in `.env`. Application source and `node_modules` are **not** in the snapshot — redeploy from git after a rebuild.

Companion guide: [vps-restic-gdrive-backup.md](vps-restic-gdrive-backup.md).

---

## What a snapshot contains

| Path in snapshot | Meaning |
|------------------|---------|
| Staging dir (`/var/lib/<APP_NAME>-backup/stage/`) | Consistent `app.sqlite` dump + copied `.env` |
| Absolute `DATA_DIR` tree | Uploads and other files under `/data`, excluding the live DB and WAL sidecars |

Live SQLite is never copied as-is; restore the staged dump when replacing the DB.

---

## Verify backups

```bash
sudo -i
set -a
source /etc/<APP_NAME>-backup/restic.env
set +a

restic snapshots --tag <APP_NAME>
restic ls latest --tag <APP_NAME>
```

Confirm you see the staging dump, `.env`, and files under `DATA_DIR`.

---

## Safe restore drill (non-destructive)

Prefer the installed helper:

```bash
sudo -i
set -a
source /etc/<APP_NAME>-backup/restic.env
set +a

# Optional: RESTORE_ROOT=/var/tmp/my-drill RESTORE_SNAPSHOT=<id>
/usr/local/sbin/<APP_NAME>-restore
```

Or manually:

```bash
RESTORE_ROOT=/var/tmp/<APP_NAME>-restore
mkdir -p "$RESTORE_ROOT"
restic restore latest --tag <APP_NAME> --target "$RESTORE_ROOT"
```

Inspect under `$RESTORE_ROOT` before touching the live app. Do **not** restore directly over `/var/www/...`.

---

## Rebuild / disaster recovery (outline)

1. Rebuild the VPS; install the app from git (Node/Vite build + process manager as usual).
2. Restore offline copies of `/etc/<APP_NAME>-backup/restic-password` and `rclone.conf`, then re-run setup **without** `--init-repo` (or copy secrets into place and verify `restic snapshots`).
3. Run `<APP_NAME>-restore` into a temp directory.
4. Stop the app.
5. Keep a rollback copy of live `DATA_DIR` and `.env`.
6. Replace live SQLite with the staged dump; copy `DATA_DIR` contents and `.env` into place; fix ownership/permissions.
7. Start the app and verify (login, sample reads/writes, uploads).
8. Run one manual backup after recovery succeeds.

---

## Retention

Hourly backups do **not** prune. Weekly forget/prune is installed as `<APP_NAME>-forget.timer`.

Default policy (override with `KEEP_*` env vars if needed):

- keep-hourly 48  
- keep-daily 30  
- keep-weekly 12  
- keep-monthly 12  
- then `--prune` and `restic check`

Preview:

```bash
DRY_RUN=1 /usr/local/sbin/<APP_NAME>-forget
```

Enable:

```bash
systemctl enable --now <APP_NAME>-forget.timer
```

Avoid running forget while a backup is in progress (units use `Conflicts=` with the backup service). After large prunes, empty Google Drive Trash if Drive retains deleted objects.

---

## Secrets checklist

- [ ] Offline copy of `restic-password`
- [ ] Offline copy of `rclone.conf`
- [ ] `GDRIVE_REPO` / tag documented
- [ ] Verified `snapshots` + `ls`
- [ ] Hourly backup timer enabled
- [ ] Weekly forget timer enabled
- [ ] At least one restore into `/var/tmp/...` completed
