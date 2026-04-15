# FUSE Verification — smartslc-fs on QCS605

Run each check via `adb shell "..."` from host, or directly on device shell.

---

## 1. Service running?

```bash
adb shell "systemctl status smartslc-fs --no-pager"
```

**Expected:**
```
Active: active (running)
Main PID: XXXX (smartslc-fs)
CGroup: ... └─XXXX /usr/bin/smartslc-fs /data/nd_files/log -f -o ...
```

---

## 2. Mount point live?

```bash
adb shell "mount | grep fuse"
```

**Expected:**
```
smartslc-fs on /data/nd_files/log type fuse.smartslc-fs (rw,...)
```

```bash
adb shell "df -h | grep smartslc"
```

**Expected:**
```
smartslc-fs   106G   38G   69G  36%  /data/nd_files/log
```

---

## 3. Write goes through FUSE → lands in log_real?

```bash
adb shell "echo 'verify_test' > /data/nd_files/log/verify_test.log"
adb shell "cat /data/nd_files/log/verify_test.log"
adb shell "cat /data/nd_files/log_real/verify_test.log"
```

**Expected:** Both `cat` commands print `verify_test`.

---

## 4. Flush thread working? (1-second timer)

Write something small and do NOT read it — the buffer stays dirty in RAM.
After 1-2 seconds the flush thread must flush it to log_real automatically.

```bash
adb shell "echo 'flush_timer_test' > /data/nd_files/log/flush_timer.log && sleep 2 && cat /data/nd_files/log_real/flush_timer.log"
```

**Expected:** prints `flush_timer_test` after the sleep.

---

## 5. 4KB buffer coalescing working?

Write 10 small appends. They should all coalesce into one or two writes on eMMC.

```bash
adb shell "for i in \$(seq 1 10); do echo \"line \$i\" >> /data/nd_files/log/coalesce_test.log; done && sleep 2 && wc -l /data/nd_files/log_real/coalesce_test.log"
```

**Expected:** `10 /data/nd_files/log_real/coalesce_test.log`

---

## 6. Product service logs still flowing?

Check that the actual product services can still write (FUSE is transparent to them).

```bash
adb shell "ls -lt /data/nd_files/log/conn_mgr/ | head -5"
adb shell "ls -lt /data/nd_files/log/awsiot/   | head -5"
```

**Expected:** Recent timestamps — services are writing normally through FUSE.

---

## 7. Fallback NOT triggered?

```bash
adb shell "ls /run/log-fallback 2>/dev/null && echo 'FALLBACK ACTIVE' || echo 'OK: primary storage in use'"
```

**Expected:** `OK: primary storage in use`

---

## 8. Clean up test files

```bash
adb shell "rm -f /data/nd_files/log/verify_test.log \
                  /data/nd_files/log/flush_timer.log \
                  /data/nd_files/log/coalesce_test.log"

adb shell "rm -f /data/nd_files/log_real/verify_test.log \
                  /data/nd_files/log_real/flush_timer.log \
                  /data/nd_files/log_real/coalesce_test.log"
```

---

## 9. Survive reboot?

```bash
adb reboot
# Wait for device to come back
adb wait-for-device
sleep 5
adb shell "systemctl status smartslc-fs --no-pager | grep Active"
adb shell "mount | grep fuse"
```

**Expected:** `Active: active (running)` and mount line present — service auto-started.

---

## Failure checklist

| Symptom | Likely cause | Fix |
|---|---|---|
| `Active: failed` | SELinux blocking FUSE mount | `adb shell 'echo 0 > /sys/fs/selinux/enforce'` then `systemctl start smartslc-fs` |
| Mount missing but service running | `/dev/fuse` permissions | `adb shell 'ls -la /dev/fuse'` — needs `crw-rw-rw-` |
| `log_real` file missing after write | Flush hasn't fired yet | Wait 2s or read the file (read triggers flush) |
| Service won't start — lib error | Wrong libfuse on device | Re-push `out/libfuse3-aarch64/lib/libfuse3.so.3.16.2` to `/lib/` and `/lib64/` |
| `active (running)` but mount missing | Mount point not empty | `adb shell 'ls /data/nd_files/log'` — must not be a non-empty mountpoint conflict |
