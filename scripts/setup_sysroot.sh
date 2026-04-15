#!/bin/bash
# =============================================================================
# setup_sysroot.sh — Create a minimal ARM64 Ubuntu 18.04 (bionic) sysroot
#
# This sysroot lets GCC 13 cross-compile binaries that run on glibc 2.27+
# (device has glibc 2.26 — see note below).
#
# Why: Ubuntu 24.04's aarch64-linux-gnu cross-compiler uses glibc 2.39
# stubs, producing binaries that require GLIBC_2.33+ (stat new ABI),
# GLIBC_2.34 (pthread merged into libc), GLIBC_2.38 (strtol C23). The
# device only has glibc 2.26. Building with the bionic ARM64 sysroot caps
# symbol requirements at GLIBC_2.17 for our code paths.
#
# glibc 2.26 vs 2.27 gap: the only new symbol in 2.27 is getentropy(3).
# Our code does not use getentropy — the binary will load on glibc 2.26.
#
# Output: /opt/bionic-arm64-sysroot/
# =============================================================================

set -euo pipefail

SYSROOT="/opt/bionic-arm64-sysroot"
BASE_URL="http://ports.ubuntu.com/ubuntu-ports"
TMP="/tmp/bionic-arm64-pkgs"

if [ -d "${SYSROOT}/usr/lib/aarch64-linux-gnu" ]; then
    echo "Sysroot already set up at ${SYSROOT} — skipping."
    exit 0
fi

echo "[1/3] Downloading Ubuntu 18.04 ARM64 glibc packages..."
mkdir -p "${TMP}" "${SYSROOT}"

PKGS=(
    "pool/main/g/glibc/libc6_2.27-3ubuntu1.6_arm64.deb"
    "pool/main/g/glibc/libc6-dev_2.27-3ubuntu1.6_arm64.deb"
)

for pkg in "${PKGS[@]}"; do
    fname=$(basename "${pkg}")
    if [ ! -f "${TMP}/${fname}" ]; then
        echo "  Downloading ${fname}..."
        wget -q -L "${BASE_URL}/${pkg}" -O "${TMP}/${fname}"
    fi
done

echo "[2/3] Extracting to ${SYSROOT}..."
for pkg in "${PKGS[@]}"; do
    fname=$(basename "${pkg}")
    dpkg-deb -x "${TMP}/${fname}" "${SYSROOT}"
done

echo "[3/3] Patching linker scripts for --sysroot compatibility..."
# ld's --sysroot only prepends the sysroot to paths that start with '='.
# libc.so and libpthread.so are text linker scripts — patch with sed.
# libdl.so and librt.so are SYMLINKS to /lib/... which don't exist on the host —
# replace them with inline linker scripts using '=' prefix.
LIBDIR="${SYSROOT}/usr/lib/aarch64-linux-gnu"

# 1. Replace dangling symlinks with proper linker scripts
declare -A STUB_TARGETS=(
    ["libdl.so"]="=/lib/aarch64-linux-gnu/libdl.so.2"
    ["librt.so"]="=/lib/aarch64-linux-gnu/librt.so.1"
)
for stub in "${!STUB_TARGETS[@]}"; do
    f="${LIBDIR}/${stub}"
    target="${STUB_TARGETS[$stub]}"
    # Remove the dangling symlink (or stale file)
    rm -f "${f}"
    printf "OUTPUT_FORMAT(elf64-littleaarch64)\nGROUP ( %s )\n" "${target}" > "${f}"
    echo "  Wrote linker script: ${f}"
done

# 2. Patch text linker scripts that use absolute paths (no '=' prefix)
for script in libc.so libpthread.so; do
    f="${LIBDIR}/${script}"
    [ -f "${f}" ] && [ ! -L "${f}" ] || continue
    sed -i 's| /lib/| =/lib/|g; s| /usr/lib/| =/usr/lib/|g' "${f}"
    echo "  Patched: ${f}"
done

echo ""
echo "Sysroot ready at: ${SYSROOT}"
echo "Use with: aarch64-linux-gnu-gcc --sysroot=${SYSROOT}"
