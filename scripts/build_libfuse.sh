#!/bin/bash
# =============================================================================
# build_libfuse.sh  — Build libfuse 3.9.4 for aarch64 (QCS605 / glibc 2.26)
#
# Run on the HOST (Ubuntu 20.04+) build machine — NOT on the device.
#
# Output:
#   out/libfuse3-aarch64/lib/libfuse3.so.3.9.4   (shared library)
#   out/libfuse3-aarch64/lib/libfuse3.so.3        (soname symlink)
#   out/libfuse3-aarch64/include/fuse3/           (headers for cross-compile)
#
# Usage:
#   chmod +x scripts/build_libfuse.sh
#   ./scripts/build_libfuse.sh
# =============================================================================

set -euo pipefail

LIBFUSE_VERSION="3.16.2"
LIBFUSE_URL="https://github.com/libfuse/libfuse/releases/download/fuse-${LIBFUSE_VERSION}/fuse-${LIBFUSE_VERSION}.tar.gz"
LIBFUSE_TAR="fuse-${LIBFUSE_VERSION}.tar.gz"
LIBFUSE_SRC="fuse-${LIBFUSE_VERSION}"
CROSS_PREFIX="aarch64-linux-gnu"
OUTPUT_DIR="$(pwd)/out/libfuse3-aarch64"
BUILD_DIR="/tmp/libfuse-krait-build"

# ---------------------------------------------------------------------------
# 0. Ensure bionic ARM64 sysroot exists
# ---------------------------------------------------------------------------
SYSROOT="/opt/bionic-arm64-sysroot"
if [ ! -d "${SYSROOT}/usr/lib/aarch64-linux-gnu" ]; then
    echo "[0/6] Setting up bionic ARM64 sysroot (needed for glibc 2.26 compat)..."
    sudo bash "$(dirname "$0")/setup_sysroot.sh"
fi

# ---------------------------------------------------------------------------
# 1. Install host tools
# ---------------------------------------------------------------------------
echo "[1/6] Installing host build tools..."
sudo apt-get install -y \
    gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
    meson ninja-build pkg-config wget \
    2>/dev/null || true
echo "  meson version: $(meson --version)"

# ---------------------------------------------------------------------------
# 2. Download libfuse source
# ---------------------------------------------------------------------------
echo "[2/6] Downloading libfuse ${LIBFUSE_VERSION}..."
mkdir -p "${BUILD_DIR}" && cd "${BUILD_DIR}"
if [ ! -f "${LIBFUSE_TAR}" ]; then
    wget -q --show-progress -L "${LIBFUSE_URL}" -O "${LIBFUSE_TAR}"
fi
if [ ! -d "${LIBFUSE_SRC}" ]; then
    tar xzf "${LIBFUSE_TAR}"
fi

# ---------------------------------------------------------------------------
# 3. Write meson cross-file using zig cc as cross-compiler
#    zig cc -target aarch64-linux-gnu.2.17 produces binaries that run on
#    any glibc >= 2.17, including the device's glibc 2.26.  No sysroot
#    mixing, no linker OOM — zig bundles its own glibc headers internally.
# ---------------------------------------------------------------------------
echo "[3/6] Writing meson cross-file..."
ZIG="/tmp/zig-linux-x86_64-0.13.0/zig"
if [ ! -x "${ZIG}" ]; then
    echo "ERROR: zig not found. Download it:"
    echo "  wget -O /tmp/zig.tar.xz https://ziglang.org/download/0.13.0/zig-linux-x86_64-0.13.0.tar.xz"
    echo "  tar xf /tmp/zig.tar.xz -C /tmp"
    exit 1
fi

# zig wrapper scripts for meson (meson requires executable files, not inline cmds)
# zig wrapper: intercept -Wl,--version (meson linker detection) and emit
# an LLD-compatible version string so meson recognizes the linker.
cat > "${BUILD_DIR}/zig-cc" << 'WEOF'
#!/bin/sh
# Meson linker detection: -Wl,--version must print something containing "LLD"
for arg in "$@"; do
    case "$arg" in
        -Wl,--version)
            echo "LLD 17.0.0 (compatible; zig ld 0.13.0)"
            exit 0
            ;;
    esac
done
exec /tmp/zig-linux-x86_64-0.13.0/zig cc -target aarch64-linux-gnu.2.17 "$@"
WEOF
chmod +x "${BUILD_DIR}/zig-cc"

cat > "${BUILD_DIR}/zig-ar" << 'WEOF'
#!/bin/sh
exec /tmp/zig-linux-x86_64-0.13.0/zig ar "$@"
WEOF
chmod +x "${BUILD_DIR}/zig-ar"

cat > "${BUILD_DIR}/krait-cross.ini" << 'EOF'
[binaries]
c          = '/tmp/libfuse-krait-build/zig-cc'
ar         = '/tmp/libfuse-krait-build/zig-ar'
strip      = 'aarch64-linux-gnu-strip'
pkg-config = 'pkg-config'

[properties]
needs_exe_wrapper = true

[built-in options]
c_args      = []
c_link_args = []

[host_machine]
system     = 'linux'
cpu_family = 'aarch64'
cpu        = 'aarch64'
endian     = 'little'
EOF

# ---------------------------------------------------------------------------
# 4. Configure with meson
# ---------------------------------------------------------------------------
echo "[4/6] Configuring libfuse (meson)..."
cd "${BUILD_DIR}/${LIBFUSE_SRC}"
rm -rf build-krait
# --prefix=/usr: bakes /usr/bin/fusermount3 as the runtime helper path inside
#   libfuse3.so — must match where we push fusermount3 on the device.
# DESTDIR is used at install time to redirect files into OUTPUT_DIR staging area.
meson setup build-krait \
    --cross-file="${BUILD_DIR}/krait-cross.ini" \
    --prefix=/usr \
    --libdir=lib \
    --includedir=include/fuse3 \
    -Ddefault_library=shared \
    -Ddisable-mtab=true \
    -Duseroot=false \
    -Dexamples=false \
    -Dtests=false \
    -Dutils=false

# ---------------------------------------------------------------------------
# 5. Build and install
# ---------------------------------------------------------------------------
echo "[5/6] Building..."
ninja -C build-krait
echo "[5/6] Installing to ${OUTPUT_DIR} (staging: DESTDIR)..."
# DESTDIR stages files under OUTPUT_DIR mirroring the /usr layout on device:
#   ${OUTPUT_DIR}/usr/lib/libfuse3.so.3.16.2
#   ${OUTPUT_DIR}/usr/bin/fusermount3
#   ${OUTPUT_DIR}/usr/include/fuse3/
DESTDIR="${OUTPUT_DIR}" ninja -C build-krait install 2>&1 \
    | grep -v "99-fuse3.rules\|install_helper\|Permission denied" || true

# Create flat output dirs (deploy script expects lib/ and bin/ at top level)
mkdir -p "${OUTPUT_DIR}/lib" "${OUTPUT_DIR}/bin" "${OUTPUT_DIR}/include"
if [ -d "${OUTPUT_DIR}/usr/lib" ]; then
    cp -a "${OUTPUT_DIR}/usr/lib/"*fuse* "${OUTPUT_DIR}/lib/" 2>/dev/null || true
    cp -a "${OUTPUT_DIR}/usr/lib/pkgconfig" "${OUTPUT_DIR}/lib/" 2>/dev/null || true
fi
if [ -d "${OUTPUT_DIR}/usr/bin" ]; then
    cp -a "${OUTPUT_DIR}/usr/bin/fusermount3" "${OUTPUT_DIR}/bin/" 2>/dev/null || true
fi
if [ -d "${OUTPUT_DIR}/usr/include" ]; then
    cp -a "${OUTPUT_DIR}/usr/include/"* "${OUTPUT_DIR}/include/" 2>/dev/null || true
fi

# Verify
if [ ! -f "${OUTPUT_DIR}/lib/libfuse3.so.3."* ] 2>/dev/null; then
    LIB_CHECK=$(ls "${OUTPUT_DIR}/lib/libfuse3.so."* 2>/dev/null | head -1)
    if [ -z "${LIB_CHECK}" ]; then
        echo "ERROR: libfuse library not found in ${OUTPUT_DIR}/lib/"
        exit 1
    fi
fi

# ---------------------------------------------------------------------------
# 6. Create soname symlinks (if not already created by install)
# ---------------------------------------------------------------------------
echo "[6/6] Creating symlinks..."
cd "${OUTPUT_DIR}/lib"
LIB_REAL=$(ls libfuse3.so.* 2>/dev/null | grep -v '\.so$' | sort -V | tail -1)
if [ -n "${LIB_REAL}" ]; then
    SONAME="libfuse3.so.3"
    [ -L "${SONAME}" ] || ln -sf "${LIB_REAL}" "${SONAME}"
    [ -L "libfuse3.so" ] || ln -sf "${SONAME}" "libfuse3.so"
    echo "  ${LIB_REAL}"
    echo "  ${SONAME} -> ${LIB_REAL}"
    echo "  libfuse3.so -> ${SONAME}"
fi

echo ""
echo "======================================================"
echo " Build complete!"
echo " Library  : ${OUTPUT_DIR}/lib/${LIB_REAL}"
echo " Headers  : ${OUTPUT_DIR}/include/fuse3/"
echo " Next step: run scripts/deploy_krait.sh"
echo "======================================================"
