# Logic — smartslc-fs (FUSE Log Filesystem)

## What Problem Does This Solve?

The Krait device (Qualcomm QCS605) has an eMMC chip with limited write endurance. Multiple product services write diagnostic logs to `/data/nd_files/log/` on an ext4 partition. These log writes cause **Write Amplification Factor (WAF)** — the eMMC receives more bytes than the application actually wrote.

### WAF Sources (Without FUSE)

When an app writes a 100-byte log line directly to ext4:

1. **Sub-page write amplification**: eMMC NAND pages are 4 KB. Writing 100 bytes requires reading the existing 4 KB page, modifying 100 bytes, and writing the full 4 KB page back. This is a **40x amplification** for tiny writes.

2. **Journal metadata**: Every `fsync()` forces ext4 to commit a journal transaction (~5 KB of metadata per commit). Apps that call fsync after every write line cause one journal commit per line.

3. **FTL (Flash Translation Layer)**: The eMMC controller's internal garbage collection and wear leveling add further amplification on top of everything above.

**Result**: 1.5 GB of log data was causing ~4 GB of actual NAND writes — a ~2.7x WAF at the filesystem level (and higher at the NAND level).

---

## How FUSE Solves This

smartslc-fs is a FUSE (Filesystem in Userspace) passthrough filesystem that sits between the apps and ext4:

```
App writes 100 bytes to /data/nd_files/log/service.log
      │
      ▼
┌─────────────────────────────────────────┐
│  FUSE kernel module (kernel space)      │
│  intercepts VFS operations              │
└──────────────┬──────────────────────────┘
               │
               ▼
┌─────────────────────────────────────────┐
│  smartslc-fs (user space daemon)        │
│                                         │
│  ┌─────────────────────────────────┐    │
│  │  4 KB Buffer (per open file)    │    │
│  │  [100 bytes used / 4096 total]  │    │
│  └─────────────────────────────────┘    │
│                                         │
│  Buffer not full yet → hold data,       │
│  return success to app immediately.     │
│                                         │
│  Buffer full (4096 bytes) →             │
│  pwrite() exactly 4 KB to ext4,         │
│  aligned to NAND page boundary.         │
└──────────────┬──────────────────────────┘
               │
               ▼
┌─────────────────────────────────────────┐
│  ext4 on /data/nd_files/log_real/       │
│  receives only 4KB-aligned writes       │
└─────────────────────────────────────────┘
```

### Three WAF Reduction Mechanisms

#### 1. Write Coalescing (Sub-page → Full-page)

Multiple small app writes (50-500 bytes each) are buffered in a 4 KB buffer. Only when the buffer is full (exactly one NAND page) do we issue a single `pwrite()` to ext4. This eliminates sub-page write amplification entirely.

**Without FUSE**: 40 × `write(100 bytes)` → 40 × read-modify-write of 4 KB pages = 160 KB of NAND I/O

**With FUSE**: 40 × `write(100 bytes)` → 1 × `pwrite(4096 bytes)` = 4 KB of NAND I/O → **40x reduction**

#### 2. fsync Absorption (Journal Commit Elimination)

Apps call `fsync()` after writes for durability. Each `fsync()` forces ext4 to flush its journal — ~5 KB of metadata per commit. smartslc-fs intercepts `fsync()` via the FUSE ops table and returns success immediately (no-op). Data durability is instead provided by:

- `pwrite()` puts data into ext4's page cache immediately
- ext4's background writeback commits dirty pages to eMMC within `commit=60` seconds
- The flush thread ensures partial buffers are pwritten within 1 second

**Without FUSE**: 100 `fsync()` calls = 100 journal commits = ~500 KB of metadata writes

**With FUSE**: 100 `fsync()` calls = 0 journal commits = 0 KB of metadata writes

#### 3. O_APPEND Correction

Apps open log files with `O_APPEND`. On Linux, `pwrite()` on an `O_APPEND` fd has a [documented kernel bug](https://man7.org/linux/man-pages/man2/pwrite.2.html#BUGS) — it ignores the offset and always appends at EOF. smartslc-fs strips `O_APPEND` from the underlying ext4 fd, ensuring `pwrite()` honors the tracked buffer offset. The FUSE kernel module still provides O_APPEND semantics to apps (sets offset = file size before calling our write handler).

---

## Architecture

### Components

```
src/main.cpp              Entry point. Starts flush thread, calls fuse_main()
src/passthrough_ops.cpp    All FUSE callbacks (open, create, read, write, flush, release, fsync, etc.)
src/buffer_manager.cpp     flush_buffer_locked() — pwrite buffer to ext4
src/flush_thread.cpp       Background thread — flushes stale buffers every 1 second
src/file_context.cpp       Global linked list of open file contexts
src/fallback.cpp           Fallback to tmpfs on storage failure
```

### Per-file State (FileContext)

Every open file gets a `FileContext` struct:

```
FileContext {
    fd:          underlying ext4 file descriptor
    buf[4096]:   write buffer (one NAND page)
    buf_used:    bytes currently in buffer (0 to 4096)
    buf_offset:  file offset where buf[0] maps to
    last_write:  timestamp of most recent write (for stale detection)
    lock:        mutex protecting all mutable fields
    prev/next:   doubly-linked list pointers (for flush thread traversal)
}
```

### Data Flow — Write Path

```
logfs_write(path, data, size, offset) {
    1. If incoming offset ≠ buf_end → flush current buffer (non-sequential detect)
    2. If buffer empty → set buf_offset = offset
    3. Copy data into buf (may span multiple 4KB chunks)
    4. If buf_used == 4096 → pwrite(fd, buf, 4096, buf_offset) to ext4
    5. Return size to app (always succeeds unless hw failure)
}
```

### Data Flow — Flush Path (File Close)

```
logfs_flush(path, fi) {
    1. flush_buffer_locked(ctx) → pwrite remaining buf_used bytes to ext4
    2. No fdatasync/fsync — ext4 commit=60 handles writeback
    3. Return 0
}
```

### Data Flow — Background Flush Thread

```
Every 1 second:
    for each open FileContext:
        if buf_used > 0 AND last_write >= 1 sec ago:
            flush_buffer_locked(ctx)    // partial buffer → ext4 page cache

    Every 60 seconds:
        dump metrics to /tmp/smartslc-metrics.log
```

This ensures partial buffers (< 4 KB) don't sit indefinitely. If an app writes 200 bytes and then stops, the data reaches ext4 within 1 second.

---

## Measured Results

### FUSE-layer WAF (from metrics)

```
waf = pwrite_bytes / fuse_bytes_in = 0.999 (essentially 1.0x — perfect)
```

The FUSE layer itself adds zero amplification. Every byte the app writes to the FUSE mount results in exactly one byte pwritten to ext4.

### System-level I/O (from /proc/PID/io)

| Metric                | Before all fixes | After all fixes | Improvement |
|-----------------------|------------------|-----------------|-------------|
| write_bytes (120s)    | 13.4 MB          | 1.52 MB         | **8.8x less** |
| WAF (process level)   | ~6.7x            | ~1.0x           | Eliminated  |

### Expected Hourly Impact

| Metric             | Without FUSE | With FUSE (fixed) | Savings |
|--------------------|--------------|--------------------|---------|
| Log data from apps | 1.5 GB       | 1.5 GB             | —       |
| Actual eMMC writes | ~4 GB (logs) | ~1.5 GB (logs)     | ~2.5 GB/hr |
| Total eMMC writes  | ~8.5 GB/hr   | ~6 GB/hr           | ~2.5 GB/hr |

### Why "Only" ~2.5 GB Savings Matters

eMMC endurance is measured in Total Bytes Written (TBW). If the device runs 24/7:

- **Without FUSE**: 8.5 GB/hr × 24 × 365 = ~74 TB/year
- **With FUSE**: 6.0 GB/hr × 24 × 365 = ~52 TB/year
- **Savings**: ~22 TB/year → **extends eMMC lifetime by ~30%**

For a fleet of thousands of Krait devices, this is significant.

---

## Metrics

Metrics are written to `/tmp/smartslc-metrics.log` every 60 seconds (on tmpfs — no eMMC wear).

### How to Check

```bash
adb shell "cat /tmp/smartslc-metrics.log"         # all entries since daemon start
adb shell "tail -1 /tmp/smartslc-metrics.log"     # latest entry
```

### Fields

| Field     | Meaning                                        |
|-----------|------------------------------------------------|
| `wr`      | Total write() calls from apps                  |
| `in`      | Total MB received from apps                    |
| `pw`      | Total pwrite() calls to ext4                   |
| `out`     | Total MB pwritten to ext4                      |
| `fl`      | logfs_flush callbacks (= file closes)           |
| `fsync_nop` | App fsync() calls intercepted (no-op'd)      |
| `nonseq`  | Non-sequential offset detections (pre-flushes) |
| `bg`      | Background flush thread flushes                |
| `opens`   | Total file opens (open + create)               |
| `waf`     | out / in — should be ~1.0                      |

### Key Things to Watch

- **`waf`** should stay between 0.95 and 1.05. If it spikes above 1.5, investigate.
- **`nonseq`** should stay low. High values mean apps are doing random writes (not expected for logs).
- **`fsync_nop`** shows how many fsync calls we absorb. Higher = more savings.
- **`bg`** shows flush thread activity. If this is very high, apps are writing small bursts with long pauses.

---

## Future Expansion

The FUSE layer currently handles only logs (~1.5 GB/hr). Other write-heavy paths on Krait (analytics uploads, config files, database writes) could also be routed through FUSE with per-path policies:

- **Larger buffers** for sequential bulk writes (analytics)
- **Write-back caching** for frequently-updated small files (config, counters)
- **Deduplication** for repeated identical writes

Each expansion would reduce total eMMC WAF further, compounding the lifetime improvement.
