# FUSE LogFS — Enhanced Passthrough Filesystem with 4KB Write Buffering & Time-Bound Flushing

## Overview

A custom FUSE (Filesystem in Userspace) passthrough filesystem designed for **embedded Linux devices** (NVIDIA Tegra, Qualcomm Snapdragon) that reduces eMMC write amplification (WAF) by:

- **4KB Write Buffering** — Accumulates small writes in memory, flushing only when a full 4096-byte (NAND flash page-aligned) block is ready.
- **Time-Bound Flushing** — A background thread flushes stale buffers after a configurable interval (default: 1 second), preventing data loss during idle periods.
- **Passthrough with Fallback** — Forwards all operations to `/data/log`; automatically fails over to `/run/log-fallback` (tmpfs) if the primary storage encounters I/O errors.
- **Thread Safety** — Per-file mutexes, a global list lock, and C11 atomics ensure safe concurrent access.

**Language:** C++ (libfuse 3.x C API wrapped in C++ compilation units)

---

## Project Structure

```
fuse_c/
├── build/                  # Build output (Tegra / default)
├── build-krait/            # Build output (Qualcomm Snapdragon / Krait)
├── cmake/
│   └── toolchains/         # CMake toolchain files for cross-compilation
│       ├── tegra.cmake
│       └── krait.cmake
├── config/
│   ├── logfs.conf          # Runtime configuration (paths, buffer size, flush interval)
│   └── logfs-defaults.h    # Compile-time default constants
├── diagrams/               # Architecture & data-flow diagrams
├── include/
│   └── logfs/
│       ├── buffer_manager.hpp
│       ├── file_context.hpp
│       ├── flush_thread.hpp
│       ├── fallback.hpp
│       ├── passthrough_ops.hpp
│       └── logfs.hpp       # Main header — includes all above
├── scripts/
│   ├── device_info.sh      # Gather device info (run on target)
│   ├── mount.sh            # Mount helper
│   └── unmount.sh          # Unmount helper
├── src/
│   ├── main.cpp            # Entry point — arg parsing, flush thread, fuse_main()
│   ├── buffer_manager.cpp  # 4KB write buffer implementation
│   ├── file_context.cpp    # Per-file context lifecycle (open/release/list)
│   ├── flush_thread.cpp    # Background time-bound flush thread
│   ├── fallback.cpp        # Fallback activation & storage-failure detection
│   └── passthrough_ops.cpp # FUSE callbacks (getattr, readdir, read, write, …)
├── systemd/
│   └── fuse-logfs.service  # systemd unit file for early-boot integration
├── tests/
│   ├── test_buffer.cpp     # Unit tests — buffer fill & flush
│   ├── test_flush_thread.cpp
│   ├── test_fallback.cpp
│   └── test_integration.cpp# End-to-end mount/write/read/unmount test
├── CMakeLists.txt          # Top-level CMake build
└── README.md               # ← This file
```

---

## Target Devices

| Device | SoC | Architecture | Notes |
|--------|-----|-------------|-------|
| **NVIDIA Tegra** | Tegra (Jetson family) | ARM64 (aarch64) | Jetson Nano / Xavier / Orin — uses eMMC or NVMe |
| **Qualcomm Snapdragon** | Snapdragon (Krait / Kryo cores) | ARM64 (aarch64) | Embedded platforms — primary storage is eMMC |

---

## Prerequisites

### Host Machine (Build Machine)

```bash
# Ubuntu / Debian
sudo apt-get update
sudo apt-get install -y \
    build-essential \
    cmake \
    pkg-config \
    libfuse3-dev \
    fuse3 \
    g++-aarch64-linux-gnu \
    gcc-aarch64-linux-gnu

# Verify FUSE 3
pkg-config --modversion fuse3
```

### Target Device

```bash
# Debian/Ubuntu-based target
sudo apt-get install -y fuse3 libfuse3-3

# Verify FUSE kernel module
sudo modprobe fuse
lsmod | grep fuse
```

---

## Step 1 — Gather Device Information

Before building, run the device info script **on each target device** to collect storage characteristics and kernel capabilities. This information determines buffer sizes, cross-compilation toolchains, and FUSE kernel support.

### Quick Command Reference

Run these on **both** the NVIDIA Tegra and Qualcomm Snapdragon targets. Copy the output and share it.

```bash
# Download and run the device info script (or copy-paste the commands below)
bash scripts/device_info.sh 2>&1 | tee /tmp/device_info_$(hostname).txt
```

### Manual Commands (if script isn't available)

```bash
#!/bin/bash
echo "=========================================="
echo " FUSE LogFS — Device Information Report"
echo "=========================================="
echo ""

# ---- 1. System Identity ----
echo ">>> 1. SYSTEM IDENTITY"
echo "Hostname     : $(hostname)"
echo "Date         : $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo "Kernel       : $(uname -r)"
echo "Architecture : $(uname -m)"
echo "OS           : $(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"')"
echo ""

# ---- 2. SoC / CPU Info ----
echo ">>> 2. SOC / CPU"
cat /proc/cpuinfo | grep -E "^(processor|model name|Hardware|CPU part|CPU implementer)" | head -20
echo ""
# NVIDIA Tegra specific
if [ -f /proc/device-tree/model ]; then
    echo "Device Tree Model: $(cat /proc/device-tree/model)"
fi
# Qualcomm specific
if [ -f /proc/device-tree/model ]; then
    echo "DT Model: $(cat /proc/device-tree/model)"
fi
if [ -d /sys/devices/soc0 ]; then
    echo "SoC Family : $(cat /sys/devices/soc0/family 2>/dev/null)"
    echo "SoC Machine: $(cat /sys/devices/soc0/machine 2>/dev/null)"
    echo "SoC SoC ID : $(cat /sys/devices/soc0/soc_id 2>/dev/null)"
fi
echo ""

# ---- 3. eMMC / Storage Info ----
echo ">>> 3. STORAGE DEVICES"
lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT,MODEL 2>/dev/null || lsblk
echo ""
echo ">>> 3a. eMMC Details (if present)"
for dev in /sys/class/block/mmcblk*; do
    [ -d "$dev" ] || continue
    devname=$(basename "$dev")
    echo "--- $devname ---"
    cat "$dev/device/type" 2>/dev/null && echo "  Type: $(cat $dev/device/type)"
    cat "$dev/device/name" 2>/dev/null && echo "  Name: $(cat $dev/device/name)"
    cat "$dev/device/cid"  2>/dev/null && echo "  CID : $(cat $dev/device/cid)"
    cat "$dev/device/csd"  2>/dev/null && echo "  CSD : $(cat $dev/device/csd)"
    # Page size / erase block size
    cat "$dev/queue/physical_block_size" 2>/dev/null && echo "  Physical Block Size: $(cat $dev/queue/physical_block_size)"
    cat "$dev/queue/logical_block_size"  2>/dev/null && echo "  Logical Block Size : $(cat $dev/queue/logical_block_size)"
    cat "$dev/queue/optimal_io_size"     2>/dev/null && echo "  Optimal I/O Size   : $(cat $dev/queue/optimal_io_size)"
    cat "$dev/queue/minimum_io_size"     2>/dev/null && echo "  Minimum I/O Size   : $(cat $dev/queue/minimum_io_size)"
    # eMMC life time estimation (important for WAF)
    cat "$dev/device/life_time" 2>/dev/null && echo "  Life Time Est: $(cat $dev/device/life_time)"
    for f in "$dev"/device/life_time_est_typ_*; do
        [ -f "$f" ] && echo "  $(basename $f): $(cat $f)"
    done
    cat "$dev/device/pre_eol_info" 2>/dev/null && echo "  Pre-EOL Info: $(cat $dev/device/pre_eol_info)"
    echo ""
done

# ---- 4. Filesystem Info ----
echo ">>> 4. MOUNTED FILESYSTEMS"
df -hT
echo ""
echo ">>> 4a. /data partition details"
mount | grep -E "/data|/var/log"
echo ""
echo ">>> 4b. tmpfs mounts"
mount | grep tmpfs
echo ""

# ---- 5. FUSE Support ----
echo ">>> 5. FUSE SUPPORT"
echo "Kernel FUSE module:"
lsmod | grep fuse || echo "  (not loaded — try: sudo modprobe fuse)"
echo ""
echo "Kernel config (if available):"
zcat /proc/config.gz 2>/dev/null | grep -i fuse || \
    grep -i fuse /boot/config-$(uname -r) 2>/dev/null || \
    echo "  (kernel config not accessible)"
echo ""
echo "FUSE device node:"
ls -la /dev/fuse 2>/dev/null || echo "  /dev/fuse not found"
echo ""
echo "libfuse version:"
fusermount3 --version 2>/dev/null || fusermount --version 2>/dev/null || echo "  fusermount not found"
echo ""
echo "pkg-config fuse3:"
pkg-config --modversion fuse3 2>/dev/null || echo "  fuse3 not found via pkg-config"
echo ""

# ---- 6. Kernel FUSE Passthrough Support ----
echo ">>> 6. FUSE PASSTHROUGH (CONFIG_FUSE_PASSTHROUGH)"
zcat /proc/config.gz 2>/dev/null | grep FUSE_PASSTHROUGH || \
    grep FUSE_PASSTHROUGH /boot/config-$(uname -r) 2>/dev/null || \
    echo "  Cannot determine (kernel config not accessible)"
echo ""

# ---- 7. Cross-Compilation Toolchain Detection ----
echo ">>> 7. COMPILER TOOLCHAIN (on target)"
gcc --version 2>/dev/null | head -1 || echo "  gcc not found"
g++ --version 2>/dev/null | head -1 || echo "  g++ not found"
cmake --version 2>/dev/null | head -1 || echo "  cmake not found"
echo ""

# ---- 8. Memory Info ----
echo ">>> 8. MEMORY"
free -h
echo ""

# ---- 9. /data and /run availability ----
echo ">>> 9. TARGET DIRECTORIES"
echo "/data/log:"
ls -la /data/log 2>/dev/null || echo "  not present (will be created)"
echo "/run/log-fallback:"
ls -la /run/log-fallback 2>/dev/null || echo "  not present (will be created on fallback)"
echo ""

echo "=========================================="
echo " END OF DEVICE INFO REPORT"
echo "=========================================="
```

> **Action:** Run the above on both target devices, save output to files, and share with the development team before proceeding to build.

---

## Step 2 — Build

### Native Build (on host or target with FUSE3 headers)

```bash
cd fuse_c
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j$(nproc)
```

### Cross-Compile for NVIDIA Tegra

```bash
cmake -B build \
    -DCMAKE_TOOLCHAIN_FILE=cmake/toolchains/tegra.cmake \
    -DCMAKE_BUILD_TYPE=Release
cmake --build build -j$(nproc)
```

### Cross-Compile for Qualcomm Snapdragon (Krait)

```bash
cmake -B build-krait \
    -DCMAKE_TOOLCHAIN_FILE=cmake/toolchains/krait.cmake \
    -DCMAKE_BUILD_TYPE=Release
cmake --build build-krait -j$(nproc)
```

The binary `fuse_logfs` will be in the respective `build/` or `build-krait/` directory.

---

## Step 3 — Deploy to Target

```bash
# Copy binary to target
scp build/fuse_logfs user@tegra-device:/usr/local/bin/
scp systemd/fuse-logfs.service user@tegra-device:/etc/systemd/system/

# On target:
sudo mkdir -p /data/log /run/log-fallback
sudo chmod 755 /usr/local/bin/fuse_logfs

# Install and enable systemd service
sudo systemctl daemon-reload
sudo systemctl enable fuse-logfs.service
```

---

## Step 4 — Mount & Run

### Manual Mount

```bash
# Create mount point (if /var/log is used, stop logging services first)
sudo mkdir -p /data/log

# Mount FUSE filesystem
sudo /usr/local/bin/fuse_logfs /var/log \
    -o allow_other,default_permissions \
    -f   # foreground (for debugging; remove for daemon mode)
```

### Unmount

```bash
sudo fusermount3 -u /var/log
```

### Via systemd

```bash
sudo systemctl start fuse-logfs
sudo systemctl status fuse-logfs

# Logs
journalctl -u fuse-logfs -f
```

---

## Step 5 — Run Tests

```bash
cd fuse_c
cmake -B build -DCMAKE_BUILD_TYPE=Debug -DBUILD_TESTS=ON
cmake --build build -j$(nproc)
cd build && ctest --output-on-failure
```

---

## Architecture

### Data Flow

```
Application (syslog, journald, etc.)
        │
        ▼
  ┌─────────────┐
  │  FUSE VFS   │  /var/log (mount point)
  └──────┬──────┘
         │  write(fd, data, 100)
         ▼
  ┌──────────────────────────────────────────┐
  │     fuse_logfs daemon (user-space)       │
  │                                          │
  │  ┌────────────────────┐                  │
  │  │ Per-File Buffer    │  4096 bytes      │
  │  │ [100B][100B]...[.] │                  │
  │  └────────┬───────────┘                  │
  │           │                              │
  │     ┌─────┴──────┐    ┌──────────────┐   │
  │     │ Size Gate  │    │  Time Gate   │   │
  │     │ buf==4096? │    │  age >= 1s?  │   │
  │     └─────┬──────┘    └──────┬───────┘   │
  │           │ YES              │ YES        │
  │           ▼                  ▼            │
  │     ┌─────────────────────────────┐      │
  │     │   pwrite() + fsync()        │      │
  │     └─────────────┬───────────────┘      │
  │                   │                      │
  │          ┌────────┴─────────┐            │
  │          │  Error?          │            │
  │          │  EIO/ENOSPC/...  │            │
  │          └───┬─────────┬───┘            │
  │          NO  │         │ YES             │
  │              ▼         ▼                 │
  │     /data/log    /run/log-fallback       │
  │     (eMMC)       (tmpfs)                 │
  └──────────────────────────────────────────┘
```

### Key Design Decisions

| Decision | Rationale |
|----------|-----------|
| **4KB buffer size** | Matches typical NAND flash page size; avoids partial-page writes that cause read-modify-erase cycles |
| **1-second flush timer** | Balances durability (max 1s data loss window) vs. WAF reduction |
| **`direct_io = 1`** | Bypasses kernel page cache to avoid double-buffering with our user-space buffer |
| **`trylock` in flush thread** | Prevents flush thread from blocking active FUSE I/O callbacks |
| **Doubly-linked list for contexts** | O(1) insertion and removal; flush thread iterates without allocation |
| **C++ implementation** | Type safety, RAII for mutex/fd management, `std::atomic`, easier testing |

### WAF Reduction Summary

| Scenario | Without Buffering | With 4KB Buffer + 1s Timer |
|----------|-------------------|----------------------------|
| 41 × 100B writes in 1s | 41 small writes + 41 fsyncs | 1 × 4KB write + 1 fsync |
| 1 × 100B write, then idle | 1 small write | Flushed after 1s |
| Continuous 50B at 10Hz | 100 writes/10s | ~1 write per 82 inputs |

---

## Configuration

### Compile-Time (config/logfs-defaults.h)

```cpp
#pragma once

#define LOGFS_BUFFER_SIZE         4096    // bytes — match target NAND page size
#define LOGFS_FLUSH_INTERVAL_SEC  1       // seconds — time-bound flush period
#define LOGFS_PRIMARY_DIR         "/data/log"
#define LOGFS_FALLBACK_DIR        "/run/log-fallback"
```

### Runtime (config/logfs.conf)

```ini
# Primary backing directory
primary_dir=/data/log

# Fallback directory (tmpfs recommended)
fallback_dir=/run/log-fallback

# Write buffer size in bytes (should match NAND page size)
buffer_size=4096

# Flush interval in seconds
flush_interval=1
```

---

## systemd Integration

The FUSE daemon must start **before** any logging service to intercept early boot logs.

See [systemd/fuse-logfs.service](systemd/fuse-logfs.service):

```ini
[Unit]
Description=FUSE LogFS — Write-Buffered Log Filesystem
DefaultDependencies=no
Before=syslog.service rsyslog.service systemd-journald.service
After=local-fs.target
RequiresMountsFor=/data

[Service]
Type=forking
ExecStart=/usr/local/bin/fuse_logfs /var/log -o allow_other,default_permissions
ExecStop=/bin/fusermount3 -u /var/log
Restart=always
RestartSec=1s
# Daemon must NOT log to /var/log (recursive mount trap)
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
```

---

## Known Limitations

1. **Offset tracking** — Uses `lseek(SEEK_END)` for flush position; correct for append-mode logs but not random-access writes. Production should track buffered region's start offset explicitly.
2. **Boot ordering** — If FUSE daemon starts after logging services, early boot messages bypass buffering. Use systemd ordering or start in fallback mode.
3. **Recursive mount trap** — Daemon must not log to its own mount point. Use `stderr`/`journal` or an external path.
4. **Crash recovery** — Daemon crash causes `ENODEV` for all `/var/log` consumers. Use `Restart=always` in systemd.
5. **Fallback is volatile** — `/run/log-fallback` on tmpfs is lost on reboot. For persistent fallback, use a non-tmpfs path.
6. **No automatic recovery** — After fallback activation, manual or periodic probing of primary storage is needed to return to normal mode.

---

## Development Roadmap

1. **Phase 1** — Gather device info from both targets (Tegra + Snapdragon)
2. **Phase 2** — Implement core C++ source files (`src/`, `include/`)
3. **Phase 3** — CMake build system with cross-compilation toolchains
4. **Phase 4** — Unit tests and integration tests
5. **Phase 5** — systemd service and deployment scripts
6. **Phase 6** — On-target validation and WAF measurement

---

## License

Internal / Proprietary — Not for external distribution.
