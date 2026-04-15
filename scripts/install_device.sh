#!/bin/bash
# =============================================================================
# install_device.sh — Push and start smartslc-fs on QCS605 via adb
#
# Run this on the HOST machine (Ubuntu) with the device connected via USB.
#
# Prerequisites (must be done once before running this):
#   1. ./scripts/build_libfuse.sh        → produces out/libfuse3-aarch64/
#   2. cmake build (see BUILD.md step 2)  → produces build-krait/smartslc-fs
#
# Usage:
#   chmod +x scripts/install_device.sh
#   ./scripts/install_device.sh
# =============================================================================

set -euo pipefail
cd "$(dirname "$0")/.."   # always run from repo root

ADB="adb"
LIB="out/libfuse3-aarch64/lib/libfuse3.so.3.16.2"
BINARY="build-krait/smartslc-fs"
CONF="config/logfs.conf"
SERVICE="systemd/smartslc-fs.service"

# ---------------------------------------------------------------------------
# Preflight checks
# ---------------------------------------------------------------------------
echo "Checking prerequisites..."

if ! $ADB devices | grep -q "device$"; then
    echo "ERROR: No adb device connected. Check USB cable and 'adb devices'."
    exit 1
fi

for f in "$LIB" "$BINARY" "$CONF" "$SERVICE"; do
    if [ ! -f "$f" ]; then
        echo "ERROR: Missing file: $f"
        echo "  Run build steps first (see BUILD.md)"
        exit 1
    fi
done
echo "  All files present. Device connected."

# ---------------------------------------------------------------------------
# STEP 1 — Push libfuse3 shared library
# What: The device has no libfuse. We push ours (built with zig cc, glibc 2.17
#       compatible). We put it in both /lib and /lib64 because the dynamic
#       linker searches both on this device. Symlinks give the soname the
#       linker expects (libfuse3.so.3).
# ---------------------------------------------------------------------------
echo ""
echo "[1/5] Pushing libfuse3 to /lib and /lib64..."
LIB_BASENAME=$(basename "$LIB")

$ADB push "$LIB" "/lib/${LIB_BASENAME}"
$ADB shell "ln -sf /lib/${LIB_BASENAME} /lib/libfuse3.so.3"
$ADB shell "ln -sf /lib/libfuse3.so.3   /lib/libfuse3.so"

$ADB push "$LIB" "/lib64/${LIB_BASENAME}"
$ADB shell "ln -sf /lib64/${LIB_BASENAME} /lib64/libfuse3.so.3"
$ADB shell "ln -sf /lib64/libfuse3.so.3   /lib64/libfuse3.so"
echo "  Done: /lib/libfuse3.so.3 → ${LIB_BASENAME}"

# ---------------------------------------------------------------------------
# STEP 2 — Push the FUSE daemon binary
# What: The main executable. It goes to /usr/bin (this device has no
#       /usr/local/bin). chmod 755 so it is executable by root (systemd runs
#       it as root because FUSE requires root for allow_other mounts).
# ---------------------------------------------------------------------------
echo ""
echo "[2/5] Pushing smartslc-fs binary to /usr/bin..."
$ADB push "$BINARY" "/usr/bin/smartslc-fs"
$ADB shell "chmod 755 /usr/bin/smartslc-fs"
echo "  Done: /usr/bin/smartslc-fs"

# ---------------------------------------------------------------------------
# STEP 3 — Push config file
# What: Runtime config file (primary_dir, fallback_dir, etc.). The daemon
#       reads this at startup. Placed in /etc as a standard config file.
# ---------------------------------------------------------------------------
echo ""
echo "[3/5] Pushing config to /etc/smartslc-fs.conf..."
$ADB push "$CONF" "/etc/smartslc-fs.conf"
$ADB shell "chmod 644 /etc/smartslc-fs.conf"
echo "  Done: /etc/smartslc-fs.conf"

# ---------------------------------------------------------------------------
# STEP 4 — Push systemd service file
# What: Tells systemd how to start the daemon — ExecStartPre prepares the
#       backing directory, ExecStart launches the daemon in foreground (-f)
#       with allow_other so product services (running as non-root) can access
#       the mount. 'Before=' ordering ensures FUSE is up before any product
#       service tries to write a log.
# ---------------------------------------------------------------------------
echo ""
echo "[4/5] Pushing service file and enabling service..."
$ADB push "$SERVICE" "/lib/systemd/system/smartslc-fs.service"
$ADB shell "chmod 644 /lib/systemd/system/smartslc-fs.service"

# daemon-reload: tells systemd to re-read the new service file from disk
$ADB shell "systemctl daemon-reload"

# enable: creates symlink so service auto-starts on every boot
$ADB shell "systemctl enable smartslc-fs.service"
echo "  Done: service enabled (will auto-start on reboot)"

# ---------------------------------------------------------------------------
# STEP 5 — Prepare backing store and start the service
# What: /data/nd_files/log_real is the physical directory where data actually
#       lives on eMMC. We create it here (the service ExecStartPre also does
#       this, but doing it now lets the initial migration happen before start).
#       Then we start the daemon — it mounts FUSE over /data/nd_files/log.
# ---------------------------------------------------------------------------
echo ""
echo "[5/5] Preparing backing store and starting service..."
$ADB shell "mkdir -p /data/nd_files/log_real && chmod 755 /data/nd_files/log_real"

# Start the service (ExecStartPre will migrate any existing logs in the background)
$ADB shell "systemctl start smartslc-fs.service"

# Give the daemon 3 seconds to mount
sleep 3

# ---------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------
echo ""
echo "======================================================"
echo " Verification"
echo "======================================================"
echo ""
echo "--- Service status ---"
$ADB shell "systemctl status smartslc-fs --no-pager | grep -E 'Active|Main PID|CGroup'"

echo ""
echo "--- FUSE mount ---"
$ADB shell "mount | grep fuse"

echo ""
echo "--- df ---"
$ADB shell "df -h | grep -E 'Filesystem|smartslc|nd_files'"

echo ""
echo "--- Quick write test ---"
$ADB shell "echo ok > /data/nd_files/log/install_test.log && sleep 2 && cat /data/nd_files/log_real/install_test.log && rm -f /data/nd_files/log/install_test.log /data/nd_files/log_real/install_test.log"

echo ""
echo "======================================================"
echo " Install complete!"
echo " See verify.md for full test procedure."
echo "======================================================"
