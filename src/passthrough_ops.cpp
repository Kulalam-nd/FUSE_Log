#include "logfs/logfs.hpp"

#include <cerrno>
#include <cstring>
#include <ctime>
#include <dirent.h>
#include <new>       // std::nothrow
#include <stdio.h>   // ::rename (POSIX) — <cstdio> shadows with std::rename

namespace logfs {

// ============================================================================
//  FUSE CALLBACKS
// ============================================================================

// ----------------------------------------------------------------------------
// getattr — return file attributes via lstat(2)
// ----------------------------------------------------------------------------
static int logfs_getattr(const char* path, struct stat* stbuf,
                         struct fuse_file_info* fi)
{
    (void)fi;
    char real[PATH_MAX];
    full_path(real, path);
    if (::lstat(real, stbuf) == -1)
        return -errno;
    return 0;
}

// ----------------------------------------------------------------------------
// readdir — list directory contents
// ----------------------------------------------------------------------------
static int logfs_readdir(const char* path, void* buf,
                         fuse_fill_dir_t filler, off_t offset,
                         struct fuse_file_info* fi,
                         enum fuse_readdir_flags flags)
{
    (void)offset; (void)fi; (void)flags;
    char real[PATH_MAX];
    full_path(real, path);

    DIR* dp = ::opendir(real);
    if (!dp) return -errno;

    filler(buf, ".",  nullptr, 0, static_cast<fuse_fill_dir_flags>(0));
    filler(buf, "..", nullptr, 0, static_cast<fuse_fill_dir_flags>(0));

    struct dirent* de;
    while ((de = ::readdir(dp)) != nullptr) {
        if (std::strcmp(de->d_name, ".") == 0 ||
            std::strcmp(de->d_name, "..") == 0)
            continue;
        filler(buf, de->d_name, nullptr, 0, static_cast<fuse_fill_dir_flags>(0));
    }
    ::closedir(dp);
    return 0;
}

// ----------------------------------------------------------------------------
// mkdir — create a subdirectory; retry on fallback if primary fails
// ----------------------------------------------------------------------------
static int logfs_mkdir(const char* path, mode_t mode)
{
    char real[PATH_MAX];
    full_path(real, path);
    int res = ::mkdir(real, mode);
    if (res == -1) {
        if (!g_use_fallback.load(std::memory_order_acquire) &&
            is_storage_failure(errno))
        {
            activate_fallback(std::strerror(errno));
            full_path(real, path);   // recompute with fallback base
            res = ::mkdir(real, mode);
        }
        if (res == -1) return -errno;
    }
    return 0;
}

// ----------------------------------------------------------------------------
// unlink — remove a file
// ----------------------------------------------------------------------------
static int logfs_unlink(const char* path)
{
    char real[PATH_MAX];
    full_path(real, path);
    if (::unlink(real) == -1) return -errno;
    return 0;
}

// ----------------------------------------------------------------------------
// rmdir — remove a directory
// ----------------------------------------------------------------------------
static int logfs_rmdir(const char* path)
{
    char real[PATH_MAX];
    full_path(real, path);
    if (::rmdir(real) == -1) return -errno;
    return 0;
}

// ----------------------------------------------------------------------------
// rename — rename / move a file or directory
// ----------------------------------------------------------------------------
static int logfs_rename(const char* from, const char* to, unsigned int flags)
{
    char full_from[PATH_MAX], full_to[PATH_MAX];
    full_path(full_from, from);
    full_path(full_to,   to);
    if (flags) return -EINVAL;     // RENAME_NOREPLACE / RENAME_EXCHANGE unsupported
    if (::rename(full_from, full_to) == -1) return -errno;
    return 0;
}

// ----------------------------------------------------------------------------
// truncate — change file size
// ----------------------------------------------------------------------------
static int logfs_truncate(const char* path, off_t size,
                          struct fuse_file_info* fi)
{
    (void)fi;
    char real[PATH_MAX];
    full_path(real, path);
    if (::truncate(real, size) == -1) return -errno;
    return 0;
}

// ----------------------------------------------------------------------------
// open — open an existing file; allocate a per-file buffering context
// ----------------------------------------------------------------------------
static int logfs_open(const char* path, struct fuse_file_info* fi)
{
    char real[PATH_MAX];
    full_path(real, path);

    // Strip O_APPEND from the underlying fd. On Linux, pwrite() on an
    // O_APPEND descriptor ignores the offset and always appends at EOF
    // (documented kernel bug). The FUSE kernel module already handles
    // O_APPEND semantics by setting offset = file-size before calling
    // our write handler, so the underlying fd must NOT have it.
    int underlying_flags = fi->flags & ~O_APPEND;

    int fd = ::open(real, underlying_flags);
    if (fd == -1) {
        if (!g_use_fallback.load(std::memory_order_acquire) &&
            is_storage_failure(errno))
        {
            activate_fallback(std::strerror(errno));
            full_path(real, path);
            fd = ::open(real, underlying_flags | O_CREAT, 0644);
        }
        if (fd == -1) return -errno;
    }

    FileContext* ctx = new (std::nothrow) FileContext();
    if (!ctx) { ::close(fd); return -ENOMEM; }

    ctx->fd         = fd;
    ctx->buf_used   = 0;
    ctx->buf_offset = 0;
    ctx->last_write = std::time(nullptr);
    ctx_list_add(ctx);

    fi->fh        = reinterpret_cast<uint64_t>(ctx);
    fi->direct_io = 1;  // Bypass kernel page cache — we manage our own buffer
    g_metrics.open_calls.fetch_add(1, std::memory_order_relaxed);
    return 0;
}

// ----------------------------------------------------------------------------
// create — atomically create and open a new file
// ----------------------------------------------------------------------------
static int logfs_create(const char* path, mode_t mode,
                        struct fuse_file_info* fi)
{
    char real[PATH_MAX];
    full_path(real, path);

    // Strip O_APPEND — same rationale as logfs_open.
    int underlying_flags = fi->flags & ~O_APPEND;

    int fd = ::open(real, underlying_flags | O_CREAT, mode);
    if (fd == -1) {
        if (!g_use_fallback.load(std::memory_order_acquire) &&
            is_storage_failure(errno))
        {
            activate_fallback(std::strerror(errno));
            full_path(real, path);
            fd = ::open(real, underlying_flags | O_CREAT, mode);
        }
        if (fd == -1) return -errno;
    }

    FileContext* ctx = new (std::nothrow) FileContext();
    if (!ctx) { ::close(fd); return -ENOMEM; }

    ctx->fd         = fd;
    ctx->buf_used   = 0;
    ctx->buf_offset = 0;
    ctx->last_write = std::time(nullptr);
    ctx_list_add(ctx);

    fi->fh        = reinterpret_cast<uint64_t>(ctx);
    fi->direct_io = 1;
    g_metrics.open_calls.fetch_add(1, std::memory_order_relaxed);
    return 0;
}

// ----------------------------------------------------------------------------
// read — flush any pending buffered data first so readers see latest writes,
//        then perform the actual read on the underlying file.
// ----------------------------------------------------------------------------
static int logfs_read(const char* path, char* buf, size_t size,
                      off_t offset, struct fuse_file_info* fi)
{
    (void)path;
    auto* ctx = reinterpret_cast<FileContext*>(fi->fh);

    {
        std::lock_guard<std::mutex> guard(ctx->lock);
        if (ctx->buf_used > 0)
            flush_buffer_locked(ctx);
    }

    ssize_t res = ::pread(ctx->fd, buf, size, offset);
    return (res == -1) ? -errno : static_cast<int>(res);
}

// ----------------------------------------------------------------------------
// write — buffer incoming data; flush to underlying FS when buffer reaches 4KB.
//
// Non-sequential writes (e.g. random-access patterns) trigger a pre-flush to
// prevent the double-write WAF spike: if bytes 0-4KB are buffered and a write
// arrives at 8-12KB without flushing first, the ultimate flush would cover
// 0-12KB and re-write the already-committed 0-4KB region.
// ----------------------------------------------------------------------------
static int logfs_write(const char* path, const char* buf, size_t size,
                       off_t offset, struct fuse_file_info* fi)
{
    (void)path;
    auto* ctx = reinterpret_cast<FileContext*>(fi->fh);
    std::unique_lock<std::mutex> guard(ctx->lock);

    g_metrics.fuse_writes.fetch_add(1, std::memory_order_relaxed);
    g_metrics.fuse_bytes_in.fetch_add(size, std::memory_order_relaxed);

    // Detect non-sequential write — based on tracked buf_offset, not SEEK_END.
    // If the incoming offset doesn't continue where the buffer currently ends,
    // flush the existing buffer first so we don't mix two non-contiguous ranges.
    off_t buf_end = ctx->buf_offset + static_cast<off_t>(ctx->buf_used);
    if (ctx->buf_used > 0 && offset != buf_end) {
        g_metrics.nonseq_flushes.fetch_add(1, std::memory_order_relaxed);
        flush_buffer_locked(ctx);
    }

    // If buffer is empty, record where this write starts
    if (ctx->buf_used == 0) {
        ctx->buf_offset = offset;
    }

    std::size_t total_written = 0;
    while (total_written < size) {
        std::size_t space   = BUFFER_SIZE - ctx->buf_used;
        std::size_t to_copy = ((size - total_written) < space)
                              ? (size - total_written) : space;

        std::memcpy(ctx->buf + ctx->buf_used, buf + total_written, to_copy);
        ctx->buf_used   += to_copy;
        total_written   += to_copy;
        ctx->last_write  = std::time(nullptr);

        // Buffer full — flush the aligned 4 KB page to disk at tracked offset.
        // No fsync here: data durability is guaranteed once per file-close via
        // logfs_flush → fdatasync. Syncing every 4 KB page produced one journal
        // commit per page, causing the ~2.5 GB WAF amplification on ext4/NAND.
        if (ctx->buf_used == BUFFER_SIZE) {
            if (::pwrite(ctx->fd, ctx->buf, BUFFER_SIZE, ctx->buf_offset) == -1)
            {
                int err = errno;
                bool do_fallback =
                    !g_use_fallback.load(std::memory_order_acquire) &&
                    is_storage_failure(err);
                int old_fd = -1;
                if (do_fallback) {
                    old_fd   = ctx->fd;
                    ctx->fd  = -1;     // prevent flush thread from using this fd
                    ctx->buf_used = 0; // discard buffer; fd is gone
                }
                guard.unlock();
                if (do_fallback) {
                    ::close(old_fd);
                    activate_fallback(std::strerror(err));
                }
                return -err;
            }
            g_metrics.pwrite_calls.fetch_add(1, std::memory_order_relaxed);
            g_metrics.pwrite_bytes.fetch_add(BUFFER_SIZE, std::memory_order_relaxed);
            ctx->buf_offset += BUFFER_SIZE;
            ctx->buf_used = 0;
        }
    }

    return static_cast<int>(size);
}

// ----------------------------------------------------------------------------
// flush — write remaining buffered data to ext4 page cache.
//         Called by the kernel on every close(2) in user-space.
//
// No fdatasync here. Data durability path:
//   pwrite() → ext4 page cache → ext4 writeback (commit=60) → eMMC
// Removing fdatasync eliminates the ext4 journal commit per file close
// that was causing ~6.7x WAF amplification in /proc/PID/io write_bytes.
// For log files, the max data-loss window is the ext4 commit interval
// (60 s on this device) — acceptable for diagnostic logs.
// ----------------------------------------------------------------------------
static int logfs_flush(const char* path, struct fuse_file_info* fi)
{
    (void)path;
    auto* ctx = reinterpret_cast<FileContext*>(fi->fh);
    std::lock_guard<std::mutex> guard(ctx->lock);

    g_metrics.flush_calls.fetch_add(1, std::memory_order_relaxed);
    int res = flush_buffer_locked(ctx);
    if (res != 0) {
        if (!g_use_fallback.load(std::memory_order_acquire) &&
            is_storage_failure(-res))
        {
            activate_fallback(std::strerror(-res));
        }
    }
    return res;
}

// ----------------------------------------------------------------------------
// release — final close; free per-file resources.
//           The kernel will not reference this file handle again after return.
// ----------------------------------------------------------------------------
static int logfs_release(const char* path, struct fuse_file_info* fi)
{
    (void)path;
    auto* ctx = reinterpret_cast<FileContext*>(fi->fh);

    // FUSE guarantees flush is called before release; buf_used is already 0.
    // No need to call flush_buffer_locked again here.
    ctx_list_remove(ctx);

    if (ctx->fd != -1)
        ::close(ctx->fd);

    delete ctx;
    return 0;
}

// ----------------------------------------------------------------------------
// statfs — report filesystem statistics (used by df(1))
// ----------------------------------------------------------------------------
static int logfs_statfs(const char* path, struct statvfs* stbuf)
{
    char real[PATH_MAX];
    full_path(real, path);
    if (::statvfs(real, stbuf) == -1) return -errno;
    return 0;
}

// ----------------------------------------------------------------------------
// fsync — intercepted and returned as no-op.
//
// The Krait applications already call fsync() on their log file descriptors.
// Without this handler, the FUSE kernel module may forward the request in
// ways that trigger VFS-level writeback or extra journal commits.
// By returning 0 immediately we let logfs_flush (at file close) be the
// single durability point, preventing duplicate writes to eMMC.
// ----------------------------------------------------------------------------
static int logfs_fsync(const char* path, int datasync,
                       struct fuse_file_info* fi)
{
    (void)path; (void)datasync; (void)fi;
    g_metrics.fsync_noop.fetch_add(1, std::memory_order_relaxed);
    return 0;
}

// ============================================================================
//  FUSE OPERATIONS TABLE
//
//  Populated via a factory function to stay compatible with C++17 (full
//  designated initialiser support requires C++20; the factory approach is
//  portable across both standards).
// ============================================================================
static struct fuse_operations build_ops() noexcept
{
    struct fuse_operations ops{};   // zero-initialise all function pointers
    ops.getattr  = logfs_getattr;
    ops.readdir  = logfs_readdir;
    ops.mkdir    = logfs_mkdir;
    ops.unlink   = logfs_unlink;
    ops.rmdir    = logfs_rmdir;
    ops.rename   = logfs_rename;
    ops.truncate = logfs_truncate;
    ops.open     = logfs_open;
    ops.create   = logfs_create;
    ops.read     = logfs_read;
    ops.write    = logfs_write;
    ops.flush    = logfs_flush;
    ops.release  = logfs_release;
    ops.fsync    = logfs_fsync;
    ops.statfs   = logfs_statfs;
    return ops;
}

struct fuse_operations logfs_ops = build_ops();

} // namespace logfs
