#!/bin/bash
# =============================================================================
# deploy_krait.sh — Build (cross-compile) and deploy smartslc-fs to QCS605
#
# Prerequisites:
#   1. scripts/build_libfuse.sh has been run  →  out/libfuse3-aarch64/ exists
#   2. adb is installed and device is connected (adb devices should list it)
#   3. cmake + aarch64-linux-gnu toolchain installed on host
#
# Usage:
#   chmod +x scripts/deploy_krait.sh
#   ./scripts/deploy_krait.sh
# =============================================================================

set -euo pipefail

ADB="adb"
LIBFUSE_OUT="$(pwd)/out/libfuse3-aarch64"
BUILD_OUT="$(pwd)/build-krait"
BINARY="smartslc-fs"
SERVICE_FILE="systemd/smartslc-fs.service"
CONF_FILE="config/logfs.conf"

# ---------------------------------------------------------------------------
# Helper: run a command on the device via adb shell
# ---------------------------------------------------------------------------
adb_sh() { ${ADB} shell "$@"; }

# ---------------------------------------------------------------------------
# 0. Sanity checks
# ---------------------------------------------------------------------------
echo "[0/8] Checking prerequisites..."

if ! ${ADB} devices | grep -q device; then
    echo "ERROR: No ADB device connected. Check USB and 'adb devices'."
    exit 1
fi

if [ ! -d "${LIBFUSE_OUT}/lib" ]; then
    echo "ERROR: libfuse not built. Run: ./scripts/build_libfuse.sh first."
    exit 1
fi

# ---------------------------------------------------------------------------
# 1. Cross-compile smartslc-fs for aarch64
# ---------------------------------------------------------------------------
echo "[1/8] Cross-compiling smartslc-fs for aarch64..."

# Point cmake to the cross-compiled libfuse headers + libs
FUSE3_LIBDIR="${LIBFUSE_OUT}/lib"
FUSE3_INCDIR="${LIBFUSE_OUT}/include"

cmake -B "${BUILD_OUT}" \
    -DCMAKE_TOOLCHAIN_FILE="cmake/toolchains/krait.cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DFUSE3_LIBDIR="${FUSE3_LIBDIR}" \
    -DFUSE3_INCDIR="${FUSE3_INCDIR}" \
    -DBUILD_TESTS=OFF \
    -Wno-dev

cmake --build "${BUILD_OUT}" -j"$(nproc)"

BINARY_PATH="${BUILD_OUT}/${BINARY}"
if [ ! -f "${BINARY_PATH}" ]; then
    echo "ERROR: Binary not found at ${BINARY_PATH}"
    exit 1
fi
echo "  Built: ${BINARY_PATH}"

# ---------------------------------------------------------------------------
# 2. Check SELinux enforce status on device
# ---------------------------------------------------------------------------
echo "[2/8] Checking SELinux enforce status on device..."
SELINUX_ENFORCE=$(adb_sh "cat /sys/fs/selinux/enforce 2>/dev/null || echo unknown")
if [ "${SELINUX_ENFORCE}" = "1" ]; then
    echo ""
    echo "  WARNING: SELinux is ENFORCING on this device."
    echo "  The FUSE mount may be denied. For initial testing, temporarily"
    echo "  set permissive mode on the device:"
    echo "    adb shell 'echo 0 > /sys/fs/selinux/enforce'"
    echo "  For production, add a proper SELinux policy module."
    echo ""
    read -r -p "  Continue deployment anyway? [y/N] " REPLY
    [[ "${REPLY}" =~ ^[Yy]$ ]] || exit 1
else
    echo "  SELinux: permissive or not enforcing — OK"
fi

# ---------------------------------------------------------------------------
# 3. Remount / or relevant partitions rw (if needed)
# ---------------------------------------------------------------------------
echo "[3/8] Ensuring /usr/bin and /lib are writable on device..."
# /dev/root is mounted rw (from df output: /dev/root 3.0G ... /)
# No remount needed — root FS is already rw

# ---------------------------------------------------------------------------
# 4. Push libfuse3 shared library to /lib and /lib64
# ---------------------------------------------------------------------------
echo "[3/8] Pushing libfuse3 to device..."

LIB_REAL=$(ls "${FUSE3_LIBDIR}"/libfuse3.so.*.*.* 2>/dev/null | sort -V | tail -1)
if [ -z "${LIB_REAL}" ]; then
    echo "ERROR: Cannot find libfuse3.so.X.Y.Z in ${FUSE3_LIBDIR}"
    exit 1
fi
LIB_BASENAME=$(basename "${LIB_REAL}")

# Push to /lib (primary for this device)
${ADB} push "${LIB_REAL}" "/lib/${LIB_BASENAME}"
adb_sh "ln -sf /lib/${LIB_BASENAME} /lib/libfuse3.so.3"
adb_sh "ln -sf /lib/libfuse3.so.3   /lib/libfuse3.so"

# Push to /lib64 as well (loader may search either)
${ADB} push "${LIB_REAL}" "/lib64/${LIB_BASENAME}"
adb_sh "ln -sf /lib64/${LIB_BASENAME} /lib64/libfuse3.so.3"
adb_sh "ln -sf /lib64/libfuse3.so.3   /lib64/libfuse3.so"

echo "  Pushed ${LIB_BASENAME} to /lib and /lib64"

# ---------------------------------------------------------------------------
# 5. Push binary to /usr/bin/smartslc-fs
# ---------------------------------------------------------------------------
echo "[4/8] Pushing binary and fusermount3 to device..."
adb push "${BINARY_PATH}" "/usr/bin/smartslc-fs"
adb shell "chmod 755 /usr/bin/smartslc-fs"

# fusermount3: standard FUSE unmount helper, needed by libfuse for auto_unmount
# and ExecStop. Ship it alongside the daemon so the mount stack is self-contained.
FUSERMOUNT3="${LIBFUSE_OUT}/bin/fusermount3"
if [ -f "${FUSERMOUNT3}" ]; then
    adb push "${FUSERMOUNT3}" "/usr/bin/fusermount3"
    adb shell "chmod 4755 /usr/bin/fusermount3"   # setuid so non-root can unmount
    echo "  Pushed fusermount3"
else
    echo "  WARNING: fusermount3 not found at ${FUSERMOUNT3} — skipping"
    echo "  (ExecStop in service file needs it; run as root for now)"
fi

# ---------------------------------------------------------------------------
# 6. Push config file
# ---------------------------------------------------------------------------
echo "[6/8] Pushing config to /etc/smartslc-fs.conf..."
${ADB} push "${CONF_FILE}" "/etc/smartslc-fs.conf"
adb_sh "chmod 644 /etc/smartslc-fs.conf"

# ---------------------------------------------------------------------------
# 7. Push systemd service file
# ---------------------------------------------------------------------------
echo "[7/8] Pushing service to /lib/systemd/system/smartslc-fs.service..."
${ADB} push "${SERVICE_FILE}" "/lib/systemd/system/smartslc-fs.service"
adb_sh "chmod 644 /lib/systemd/system/smartslc-fs.service"

# Reload systemd and enable the service
echo "  Reloading systemd daemon..."
adb_sh "systemctl daemon-reload"
adb_sh "systemctl enable smartslc-fs.service"
echo "  Service enabled."

# ---------------------------------------------------------------------------
# 8. Prepare backing store directory on device
# ---------------------------------------------------------------------------
echo "[8/8] Preparing /data/nd_files/log_real on device..."
adb_sh "mkdir -p /data/nd_files/log_real"
adb_sh "chmod 755 /data/nd_files/log_real"

# Migrate any existing log files to the backing store
# (idempotent: -n = don't overwrite, so safe to re-run)
echo "  Migrating existing logs to backing store (this may take a moment)..."
adb_sh "cp -an /data/nd_files/log/. /data/nd_files/log_real/ 2>/dev/null; true"

echo ""
echo "======================================================"
echo " Deployment complete!"
echo ""
echo " To start the service NOW (without reboot):"
echo "   adb shell systemctl start smartslc-fs.service"
echo "   adb shell systemctl status smartslc-fs.service"
echo ""
echo " To monitor logs:"
echo "   adb shell journalctl -u smartslc-fs -f"
echo ""
echo " To test write buffering:"
echo "   adb shell 'echo test > /data/nd_files/log/test_fuse.log'"
echo "   adb shell 'cat /data/nd_files/log/test_fuse.log'"
echo ""
echo " To verify mount:"
echo "   adb shell mount | grep nd_files"
echo ""
echo " To unmount / revert (for testing):"
echo "   adb shell 'umount /data/nd_files/log'"
echo "======================================================" 
