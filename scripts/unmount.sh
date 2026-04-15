#!/bin/bash
# Unmount FUSE LogFS
set -euo pipefail

MOUNTPOINT="${1:-/var/log}"
sudo fusermount3 -u "$MOUNTPOINT" 2>/dev/null || sudo fusermount -u "$MOUNTPOINT"
echo "Unmounted fuse_logfs from $MOUNTPOINT"
