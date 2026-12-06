#!/usr/bin/env bash
set -euo pipefail

# Configuration
# DEVICE="/dev/sdd1"
#DEVICE_UUID="4e7c979b-40b1-4946-86fb-f2989915dc85"
DEVICE_UUID=15f79e78-c41a-4ef8-8910-dc091210d841 
MOUNT_POINT="/mnt/backup_disk"

mkdir -p "${MOUNT_POINT}"

if ! mountpoint -q "${MOUNT_POINT}"; then
  mount "UUID=${DEVICE_UUID}" "${MOUNT_POINT}"
  df -h "${MOUNT_POINT}"
fi
