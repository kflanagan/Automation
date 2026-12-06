#!/usr/bin/env bash
set -euo pipefail
echo "Starting cp-data.sh script, which copies data from /data to /backups/data on pve-mini."

read -r -p "be sure that the backup disk is powered on. Type yes to continue: " confirmation
if [[ "$confirmation" != "yes" ]]; then
    log "Backup cancelled."
    exit 1
fi


LOG_FILE="/var/log/cp-data-$(date '+%Y%m%d-%H%M%S').log"

# Keep only the immediately previous log for this backup.
rm -f /var/log/cp-data-*.log
if [[ -f "$LOG_FILE" ]]; then
    mv "$LOG_FILE" /var/log/cp-data.log.previous
fi

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE"
}

if [[ "$(hostname)" != "pve" ]]; then
    log "Error: this script must run on pve."
    exit 1
fi

if ! mountpoint -q /data; then
    log "Warning: source /data is not online." >&2
    exit 1
fi

if ! mountpoint -q /backups; then
    log "Destination /backups is not mounted; mounting backup disk."
    if ! mount UUID=15f79e78-c41a-4ef8-8910-dc091210d841 /backups; then
        log "Error: failed to mount backup disk at /backups." >&2
        exit 1
    fi
fi

log "Starting backup from /data to /backups/data."
rsync -av /data/ /backups/data 2>&1 | tee -a "$LOG_FILE"

log "Backup completed successfully."
log "Unmounting /backups."
umount /backups
