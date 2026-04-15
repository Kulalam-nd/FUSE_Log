#!/bin/bash
# ============================================================================
# FUSE LogFS — Device Information Gathering Script
# Run this on EACH target device (NVIDIA Tegra, Qualcomm Snapdragon)
# Usage: bash device_info.sh 2>&1 | tee /tmp/device_info_$(hostname).txt
# ============================================================================

set -euo pipefail

echo "=========================================="
echo " FUSE LogFS — Device Information Report"
echo " Timestamp: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
echo " Hostname : $(hostname)"
echo "=========================================="
echo ""

# ---- 1. System Identity ----
echo ">>> 1. SYSTEM IDENTITY"
echo "Kernel       : $(uname -r)"
echo "Architecture : $(uname -m)"
echo "OS           : $(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"' || echo 'unknown')"
echo "Machine      : $(uname -m)"
echo ""

# ---- 2. SoC / CPU Info ----
echo ">>> 2. SOC / CPU"
cat /proc/cpuinfo | grep -E "^(processor|model name|Hardware|CPU part|CPU implementer|CPU architecture)" | head -20
echo ""

# Device Tree Model (works for both Tegra and Snapdragon)
if [ -f /proc/device-tree/model ]; then
    echo "Device Tree Model: $(cat /proc/device-tree/model | tr -d '\0')"
fi
if [ -f /proc/device-tree/compatible ]; then
    echo "DT Compatible    : $(cat /proc/device-tree/compatible | tr '\0' ' ')"
fi
echo ""

# Qualcomm SoC sysfs
if [ -d /sys/devices/soc0 ]; then
    echo "--- Qualcomm SoC Info ---"
    for f in family machine soc_id revision serial_number; do
        [ -f "/sys/devices/soc0/$f" ] && echo "  $f: $(cat /sys/devices/soc0/$f)"
    done
    echo ""
fi

# NVIDIA Tegra specific
if [ -d /sys/module/tegra_fuse ]; then
    echo "--- NVIDIA Tegra Info ---"
    echo "  tegra_fuse module loaded"
fi
if [ -f /etc/nv_tegra_release ]; then
    echo "  Tegra Release: $(cat /etc/nv_tegra_release | head -1)"
fi
echo ""

# ---- 3. eMMC / Storage Info ----
echo ">>> 3. STORAGE DEVICES"
lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT,MODEL,ROTA 2>/dev/null || lsblk 2>/dev/null || echo "  lsblk not available"
echo ""

echo ">>> 3a. eMMC Block Device Details"
for dev in /sys/class/block/mmcblk*; do
    [ -d "$dev" ] || continue
    devname=$(basename "$dev")
    # Skip partitions (mmcblk0p1, etc.) — only want root devices
    [[ "$devname" == *p* ]] && continue

    echo "--- $devname ---"
    [ -f "$dev/device/type" ] && echo "  Type               : $(cat $dev/device/type)"
    [ -f "$dev/device/name" ] && echo "  Name               : $(cat $dev/device/name)"
    [ -f "$dev/device/cid" ]  && echo "  CID                : $(cat $dev/device/cid)"
    [ -f "$dev/device/csd" ]  && echo "  CSD                : $(cat $dev/device/csd)"
    [ -f "$dev/device/date" ] && echo "  Manufacture Date   : $(cat $dev/device/date)"
    [ -f "$dev/device/fwrev" ] && echo "  Firmware Rev       : $(cat $dev/device/fwrev)"
    [ -f "$dev/device/hwrev" ] && echo "  Hardware Rev       : $(cat $dev/device/hwrev)"
    [ -f "$dev/device/manfid" ] && echo "  Manufacturer ID    : $(cat $dev/device/manfid)"
    [ -f "$dev/device/oemid" ] && echo "  OEM ID             : $(cat $dev/device/oemid)"
    [ -f "$dev/size" ]        && echo "  Size (512B sectors): $(cat $dev/size)"

    # Block queue parameters (critical for buffer size decision)
    echo "  --- I/O Queue Parameters ---"
    [ -f "$dev/queue/physical_block_size" ] && echo "  Physical Block Size: $(cat $dev/queue/physical_block_size) bytes"
    [ -f "$dev/queue/logical_block_size" ]  && echo "  Logical Block Size : $(cat $dev/queue/logical_block_size) bytes"
    [ -f "$dev/queue/optimal_io_size" ]     && echo "  Optimal I/O Size   : $(cat $dev/queue/optimal_io_size) bytes"
    [ -f "$dev/queue/minimum_io_size" ]     && echo "  Minimum I/O Size   : $(cat $dev/queue/minimum_io_size) bytes"
    [ -f "$dev/queue/max_sectors_kb" ]      && echo "  Max Sectors KB     : $(cat $dev/queue/max_sectors_kb)"
    [ -f "$dev/queue/discard_granularity" ] && echo "  Discard Granularity: $(cat $dev/queue/discard_granularity) bytes"

    # eMMC health / lifetime (EXT_CSD fields)
    echo "  --- eMMC Health ---"
    for lf in "$dev"/device/life_time_est_typ_*; do
        [ -f "$lf" ] && echo "  $(basename $lf): $(cat $lf)"
    done
    [ -f "$dev/device/pre_eol_info" ] && echo "  Pre-EOL Info       : $(cat $dev/device/pre_eol_info)"

    # Enhanced area info
    [ -f "$dev/device/enhanced_area_offset" ] && echo "  Enhanced Area Off  : $(cat $dev/device/enhanced_area_offset)"
    [ -f "$dev/device/enhanced_area_size" ]   && echo "  Enhanced Area Size : $(cat $dev/device/enhanced_area_size)"

    echo ""
done

echo ">>> 3b. NVMe Devices (Jetson NVMe if applicable)"
if command -v nvme &>/dev/null; then
    nvme list 2>/dev/null || echo "  No NVMe devices or nvme-cli not available"
else
    ls /dev/nvme* 2>/dev/null && echo "  nvme-cli not installed (sudo apt install nvme-cli)" || echo "  No NVMe devices found"
fi
echo ""

# ---- 4. Filesystem Info ----
echo ">>> 4. MOUNTED FILESYSTEMS"
df -hT 2>/dev/null || df -h
echo ""

echo ">>> 4a. /data partition details"
mount | grep -E "/data" || echo "  /data not mounted"
echo ""

echo ">>> 4b. /var/log details"
mount | grep -E "/var/log" || echo "  /var/log uses root filesystem"
echo ""
echo "  /var/log disk usage:"
du -sh /var/log 2>/dev/null || echo "  cannot read /var/log"
echo ""

echo ">>> 4c. tmpfs mounts"
mount | grep tmpfs
echo ""

# ---- 5. FUSE Support ----
echo ">>> 5. FUSE SUPPORT"
echo "--- Kernel Module ---"
if lsmod 2>/dev/null | grep -q fuse; then
    lsmod | grep fuse
else
    echo "  fuse module not loaded"
    echo "  Try: sudo modprobe fuse"
fi
echo ""

echo "--- Kernel Config ---"
if [ -f /proc/config.gz ]; then
    zcat /proc/config.gz | grep -i "CONFIG_FUSE" || echo "  No FUSE config entries"
elif [ -f "/boot/config-$(uname -r)" ]; then
    grep -i "CONFIG_FUSE" "/boot/config-$(uname -r)" || echo "  No FUSE config entries"
else
    echo "  Kernel config not accessible"
    echo "  Check: /proc/config.gz or /boot/config-$(uname -r)"
fi
echo ""

echo "--- /dev/fuse ---"
ls -la /dev/fuse 2>/dev/null || echo "  /dev/fuse not found (modprobe fuse)"
echo ""

echo "--- FUSE Userspace Tools ---"
fusermount3 --version 2>/dev/null || fusermount --version 2>/dev/null || echo "  fusermount not found"
echo ""
pkg-config --modversion fuse3 2>/dev/null && echo "  (fuse3 pkg-config OK)" || echo "  fuse3 not found via pkg-config (install libfuse3-dev)"
echo ""

# ---- 6. FUSE Passthrough Support ----
echo ">>> 6. FUSE PASSTHROUGH (CONFIG_FUSE_PASSTHROUGH)"
if [ -f /proc/config.gz ]; then
    zcat /proc/config.gz | grep FUSE_PASSTHROUGH || echo "  CONFIG_FUSE_PASSTHROUGH not set"
elif [ -f "/boot/config-$(uname -r)" ]; then
    grep FUSE_PASSTHROUGH "/boot/config-$(uname -r)" || echo "  CONFIG_FUSE_PASSTHROUGH not set"
else
    echo "  Cannot determine (kernel config not accessible)"
fi
echo ""

# ---- 7. Compiler / Toolchain ----
echo ">>> 7. COMPILER TOOLCHAIN (on target)"
gcc --version 2>/dev/null | head -1 || echo "  gcc not installed"
g++ --version 2>/dev/null | head -1 || echo "  g++ not installed"
cmake --version 2>/dev/null | head -1 || echo "  cmake not installed"
make --version 2>/dev/null | head -1 || echo "  make not installed"
echo ""

# ---- 8. Memory Info ----
echo ">>> 8. MEMORY"
free -h
echo ""

# ---- 9. Target Directory Availability ----
echo ">>> 9. TARGET DIRECTORIES"
echo "/data/log:"
if [ -d /data/log ]; then
    ls -la /data/log | head -10
    echo "  (disk usage: $(du -sh /data/log 2>/dev/null | cut -f1))"
else
    echo "  Not present — will be created"
fi
echo ""
echo "/run/log-fallback:"
if [ -d /run/log-fallback ]; then
    ls -la /run/log-fallback | head -10
else
    echo "  Not present — created automatically on fallback"
fi
echo ""

# ---- 10. TRIM / Discard Support ----
echo ">>> 10. TRIM / DISCARD SUPPORT"
for dev in /sys/class/block/mmcblk*; do
    [ -d "$dev" ] || continue
    devname=$(basename "$dev")
    [[ "$devname" == *p* ]] && continue
    echo "--- $devname ---"
    [ -f "$dev/queue/discard_max_bytes" ] && echo "  Discard Max Bytes  : $(cat $dev/queue/discard_max_bytes)"
    [ -f "$dev/queue/discard_granularity" ] && echo "  Discard Granularity: $(cat $dev/queue/discard_granularity)"
    [ -f "$dev/queue/discard_zeroes_data" ] && echo "  Discard Zeroes Data: $(cat $dev/queue/discard_zeroes_data 2>/dev/null || echo N/A)"
done
echo ""

# ---- 11. I/O Scheduler ----
echo ">>> 11. I/O SCHEDULER"
for dev in /sys/class/block/mmcblk*; do
    [ -d "$dev" ] || continue
    devname=$(basename "$dev")
    [[ "$devname" == *p* ]] && continue
    [ -f "$dev/queue/scheduler" ] && echo "  $devname scheduler: $(cat $dev/queue/scheduler)"
done
echo ""

echo "=========================================="
echo " END OF DEVICE INFO REPORT"
echo " Save this output: /tmp/device_info_$(hostname).txt"
echo "=========================================="
