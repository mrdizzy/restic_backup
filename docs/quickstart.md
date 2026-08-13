# Quickstart

Root on Debian/Ubuntu. App at `/var/www/myapp` with `data/` + `.env`. Source/`node_modules` are not backed up.

## 1. Copy scripts to the VPS

```bash
# from your machine (needs the whole scripts/ folder)
scp -r scripts root@VPS:/root/restic_backup/
```

Or clone this repo. Then on the VPS: `cd /root/restic_backup`.

## 2. Configure and setup

```bash
cp scripts/restic-gdrive.example.conf /root/myapp-restic.conf
# set APP_NAME=myapp
sudo bash scripts/setup-restic-gdrive.sh --config /root/myapp-restic.conf --init-repo
```

Save the printed restic password **off the VPS**.

During rclone config, typical answers:

```text
New remote:                         n
Name:                               gdrive
Storage:                            drive
Google Application Client ID:       Enter (blank)
OAuth Client Secret:                Enter (blank)
Scope:                              drive.file   (or drive)
Service Account File:               Enter (blank)
Edit advanced config:               n
Use auto config/browser on VPS:     n
```

VPS prints `rclone authorize "drive" "…"`. Run that **exact** command on a desktop with a browser, sign in, paste the JSON token back at `config_token>`. Then:

```text
Configure as Shared Drive (Team Drive)?  n
Keep this "gdrive" remote?               y
```

Reconnect (existing Drive repo): restore `/etc/myapp-backup/restic-password` and `rclone.conf`, then re-run setup **without** `--init-repo`.

## 3. Enable and verify

```bash
systemctl enable --now myapp-backup.timer myapp-forget.timer
systemctl start myapp-backup.service
```

Check snapshots (load env first whenever you use restic):

```bash
set -a; source /etc/myapp-backup/restic.env; set +a
restic snapshots --tag myapp          # list snapshots
restic ls latest --tag myapp          # files in latest snapshot
```

## 4. Restore (to a temp dir only)

```bash
set -a; source /etc/myapp-backup/restic.env; set +a
/usr/local/sbin/myapp-restore   # → /var/tmp/myapp-restore
```

Stop the app → copy staged DB/`.env` and `DATA_DIR` into place → start → verify. Do not restore over the live tree blindly.

More detail: [runbook](backup-and-restore-runbook.md) · [full guide](vps-restic-gdrive-backup.md)
