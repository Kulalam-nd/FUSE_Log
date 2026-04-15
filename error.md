# Error Log — smartslc-fs (FUSE Log Filesystem)

This document tracks every bug/issue found in the codebase, how it was diagnosed, and the fix applied.

---

## Error #1 — `fsync()` after every 4 KB pwrite (WAF amplification)

**Date found**: April 14, 2026

**Symptom**: Krait writes ~8.5 GB/hr to eMMC instead of expected ~6 GB. Logs account for 1.5 GB of data, but cause ~4 GB of actual disk writes.

**Root cause**: Inside `logfs_write()`, after every full 4 KB buffer was pwritten to ext4, `::fsync(ctx->fd)` was called immediately. The same `::fsync()` was also inside `flush_buffer_locked()`, called by both the background flush thread (every 1 second) and `logfs_flush()` (every file close).

For 1.5 GB of logs at 4 KB per page, this produced ~375,000 individual `fsync` calls. Each `fsync` forces an ext4 journal commit, which writes:
- 4 KB inode block update
- ~512 B journal descriptor block
- ~512 B journal commit block

So each 4 KB of user data caused ~9 KB of actual NAND writes (2.25x amplification from journal overhead alone).

**Fix**: Removed `::fsync()` from `logfs_write()` inline flush and from `flush_buffer_locked()`. Moved durability to a single `fdatasync()` in `logfs_flush()` (once per file close). This batches all journal metadata into one commit per file.

**Files changed**: `src/passthrough_ops.cpp`, `src/buffer_manager.cpp`

---

## Error #2 — Race condition in `logfs_write` error path

**Date found**: April 14, 2026

**Symptom**: Potential crash/corruption (latent bug, not triggered in production yet).

**Root cause**: On pwrite failure in `logfs_write()`, the code did:
```cpp
guard.unlock();                    // releases ctx->lock
::close(ctx->fd);                  // closes fd WITHOUT lock held
ctx->fd = -1;
```
Between `guard.unlock()` and `ctx->fd = -1`, the flush thread could race in: `try_lock` succeeds, sees `buf_used > 0`, calls `pwrite()` on the fd being concurrently closed. The reused fd number could cause writes to the wrong file (use-after-close).

**Fix**: Set `ctx->fd = -1` and `ctx->buf_used = 0` while still holding the lock. Save the old fd to a local variable and close it after unlocking:
```cpp
int old_fd = ctx->fd;
ctx->fd = -1;           // under lock — flush thread will skip
ctx->buf_used = 0;
guard.unlock();
::close(old_fd);        // safe — no one else references old_fd
```

**Files changed**: `src/passthrough_ops.cpp`

---

## Error #3 — `fdatasync(-1)` crash path

**Date found**: April 14, 2026

**Symptom**: After a storage failure invalidated fd to -1, the next close(2) would trigger `logfs_flush()` which called `fdatasync(-1)`, returning spurious `-EBADF` to the application.

**Root cause**: No guard checking `ctx->fd != -1` before `fdatasync()`.

**Fix**: Added `if (ctx->fd != -1)` guard before `fdatasync()` call. (Later fdatasync was removed entirely — see Error #5.)

**Files changed**: `src/passthrough_ops.cpp`

---

## Error #4 — `O_APPEND` on underlying ext4 fd (Linux pwrite bug)

**Date found**: April 15, 2026

**Symptom**: Despite WAF fix from Error #1, `/proc/PID/io` still showed `write_bytes` at 6.7x amplification vs app data. Double writes continued.

**Root cause**: All Krait apps open log files with `O_APPEND`. Our `logfs_open()` and `logfs_create()` passed `fi->flags` directly to `::open()`, preserving `O_APPEND` on the underlying ext4 fd.

On Linux, **`pwrite()` on an O_APPEND fd ignores the offset and always appends at EOF**. This is a [documented Linux kernel bug](https://man7.org/linux/man-pages/man2/pwrite.2.html#BUGS). Our `buf_offset` tracking computed correct offsets for `pwrite()`, but Linux silently ignored them. For pure sequential appends the data landed correctly by accident (EOF == buf_offset), but this was a correctness time bomb.

**Diagnosis**: Checked `/proc/PID/fdinfo/N` on the device — all fds showed flags `0402001` (O_WRONLY|O_APPEND|O_LARGEFILE). After fix, flags became `0400001` (O_WRONLY|O_LARGEFILE — no O_APPEND).

**Fix**: Strip `O_APPEND` from flags when opening the underlying fd:
```cpp
int underlying_flags = fi->flags & ~O_APPEND;
int fd = ::open(real, underlying_flags);
```
The FUSE kernel module handles O_APPEND semantics (sets offset = file size) before calling our write handler. We don't need it on the underlying fd.

**Files changed**: `src/passthrough_ops.cpp` (`logfs_open`, `logfs_create`)

---

## Error #5 — `fdatasync` per file close (journal commit storm)

**Date found**: April 15, 2026

**Symptom**: Even after Error #4 fix, process I/O accounting showed `write_bytes` = 13.4 MB in 120s vs `wchar` = 5.8 MB — a ~2.3x residual amplification.

**Root cause**: `logfs_flush()` called `fdatasync()` on every file close. Krait apps open/close log files at ~27 files/second (5,700 opens in 4 minutes). Each `fdatasync()` forces an ext4 journal commit:
- Journal descriptor block: ~512 B
- Inode block: ~4 KB
- Journal commit block: ~512 B

At 27 commits/sec, that's ~135 KB/sec of pure journal metadata, plus it forces all dirty pages from the page cache to eMMC immediately, preventing ext4's natural batching.

**Diagnosis**: `/proc/PID/io` comparison:
| Metric               | With fdatasync | Without fdatasync |
|----------------------|----------------|-------------------|
| write_bytes (120s)   | 13.4 MB        | 1.52 MB           |
| Amplification        | 6.7x           | ~1.0x             |

The ext4 mount options confirmed `commit=60` (kernel writes dirty pages to eMMC every 60 seconds anyway), making per-close fdatasync redundant for log file durability.

**Fix**: Removed `fdatasync()` from `logfs_flush()`. Data durability path is now:
1. `pwrite()` → ext4 page cache (immediate)
2. ext4 writeback thread → eMMC (within `commit=60` seconds)
3. Flush thread ensures partial buffers are pwritten within 1 second

The max data-loss window on power failure is 60 seconds of post-pwrite data — acceptable for diagnostic logs.

**Files changed**: `src/passthrough_ops.cpp`

---

## Error #6 — Metrics going to `/dev/null`

**Date found**: April 15, 2026

**Symptom**: No metrics visible. `journalctl -u smartslc-fs` showed "No entries" / "No journal files were found."

**Root cause**: Service file has `StandardError=journal`, but the device's journald was not capturing stderr. Checking `/proc/PID/fd/2` showed `2 -> /dev/null`. All `fprintf(stderr, ...)` calls were silently discarded.

**Fix**: Changed metrics dump to write to `/tmp/smartslc-metrics.log` (on tmpfs — no eMMC wear, no FUSE recursion risk). A new line is appended every 60 seconds.

**Files changed**: `src/flush_thread.cpp`

---

## Error #7 — Missing FUSE `fsync` handler (unintercepted app fsync)

**Date found**: April 15, 2026

**Symptom**: Potential for FUSE kernel module to forward app `fsync()` calls through VFS writeback path when `ops.fsync` is NULL.

**Root cause**: Without an explicit `fsync` handler registered in the ops table, the FUSE kernel module's behavior on kernel 4.9 is undefined — it may return `-ENOSYS` or forward the request through VFS, potentially triggering page cache writeback.

**Fix**: Added `logfs_fsync()` that returns 0 immediately (no-op). Registered as `ops.fsync = logfs_fsync` in the ops table. Tracks count via `g_metrics.fsync_noop`. On the device, this counter shows ~26 calls in 12 minutes — confirming apps do call fsync, and we're correctly absorbing them.

**Files changed**: `src/passthrough_ops.cpp`
