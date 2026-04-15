#!/bin/bash
# Mount FUSE LogFS
set -euo pipefail

BINARY="${1:-/usr/local/bin/fuse_logfs}"
MOUNTPOINT="${2:-/var/log}"

sudo mkdir -p /data/log /run/log-fallback
sudo "$BINARY" "$MOUNTPOINT" -o allow_other,default_permissions
echo "Mounted fuse_logfs on $MOUNTPOINT"
