#!/usr/bin/env bash

set -euo pipefail

case "$(hostname -s)" in
	pve-mini)  remote_host=pve-tower ;;
	pve-tower) remote_host=pve-mini ;;
	*)
		printf 'Run this script on pve-mini or pve-tower.\n' >&2
		exit 1
		;;
esac

command -v unison >/dev/null 2>&1 || {
	printf 'Error: unison is required on both hosts.\n' >&2
	exit 1
}

[[ -d /data ]] || {
	printf 'Error: /data does not exist.\n' >&2
	exit 1
}

# Unison synchronizes changes in both directions and preserves deletions.
exec unison /data "ssh://${remote_host}//data" \
	-auto \
	-batch \
	-confirmbigdel=false \
	-logfile=/var/log/sync-data-unison.log