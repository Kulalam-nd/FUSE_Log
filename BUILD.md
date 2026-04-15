# Build & Deploy — smartslc-fs

## Prerequisites (host)
```bash
sudo apt-get install -y \
  gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
  cmake ninja-build meson pkg-config wget
```

---

## 1 — Build libfuse 3.9.4 for aarch64 (once)
```bash
./scripts/build_libfuse.sh
```
Output: `out/libfuse3-aarch64/lib/libfuse3.so.3.9.4`

---

## 2 — Cross-compile binary
```bash
cmake -B build-krait \
  -DCMAKE_TOOLCHAIN_FILE=cmake/toolchains/krait.cmake \
  -DCMAKE_BUILD_TYPE=Release \
  -DFUSE3_LIBDIR=$(pwd)/out/libfuse3-aarch64/lib \
  -DFUSE3_INCDIR=$(pwd)/out/libfuse3-aarch64/include \
  -DBUILD_TESTS=OFF

cmake --build build-krait -j$(nproc)
```
Output: `build-krait/smartslc-fs`

---

## 3 — Push libfuse
```bash
LIB=out/libfuse3-aarch64/lib/libfuse3.so.3.9.4

adb push $LIB /lib/libfuse3.so.3.9.4
adb shell "ln -sf /lib/libfuse3.so.3.9.4 /lib/libfuse3.so.3"
adb shell "ln -sf /lib/libfuse3.so.3     /lib/libfuse3.so"

adb push $LIB /lib64/libfuse3.so.3.9.4
adb shell "ln -sf /lib64/libfuse3.so.3.9.4 /lib64/libfuse3.so.3"
adb shell "ln -sf /lib64/libfuse3.so.3     /lib64/libfuse3.so"
```

---

## 4 — Push binary + config + service
```bash
adb push build-krait/smartslc-fs          /usr/bin/smartslc-fs
adb shell "chmod 755 /usr/bin/smartslc-fs"

adb push config/logfs.conf                /etc/smartslc-fs.conf

adb push systemd/smartslc-fs.service      /lib/systemd/system/smartslc-fs.service
```

---

## 5 — Prepare backing store (first time only)
```bash
adb shell "mkdir -p /data/nd_files/log_real"
adb shell "cp -an /data/nd_files/log/. /data/nd_files/log_real/ 2>/dev/null; true"
```

---

## 6 — Enable & start
```bash
adb shell systemctl daemon-reload
adb shell systemctl enable smartslc-fs.service
adb shell systemctl start  smartslc-fs.service
adb shell systemctl status smartslc-fs.service
```

---

## Verify
```bash
# Mount is live
adb shell "mount | grep fuse"

# Flush thread + daemon running
adb shell "journalctl -u smartslc-fs -n 30"

# Write test
adb shell "echo hello > /data/nd_files/log/test.log"
adb shell "cat /data/nd_files/log/test.log"
adb shell "cat /data/nd_files/log_real/test.log"   # same content
```

---

## SELinux (if blocked)
```bash
# Permissive for testing only
adb shell "echo 0 > /sys/fs/selinux/enforce"
```

---

## Or run everything in one shot
```bash
./scripts/deploy_krait.sh
```
