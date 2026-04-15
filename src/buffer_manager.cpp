#include "logfs/logfs.hpp"

#include <cerrno>
#include <sys/types.h>
#include <unistd.h>

namespace logfs {

// ---------------------------------------------------------------------------
// flush_buffer_locked
//
// Write ctx->buf[0..buf_used) to the underlying fd using pwrite(2).
// Durability (fdatasync) is deferred to logfs_flush — once per file close.
//
// PRECONDITION: caller holds ctx->lock.
// On success returns 0 and resets ctx->buf_used to 0.
// On failure returns negative errno; buf_used is left unchanged.
// ---------------------------------------------------------------------------
int flush_buffer_locked(FileContext* ctx) noexcept
{
    if (ctx->buf_used == 0)
        return 0;

    // Write at the tracked offset — NOT at SEEK_END.
    // SEEK_END would append even when the service is overwriting from offset 0
    // (e.g. a counter file opened without O_TRUNC). Using buf_offset ensures
    // the data lands exactly where the FUSE write callback specified.
    ssize_t written = ::pwrite(ctx->fd, ctx->buf, ctx->buf_used, ctx->buf_offset);
    if (written == -1)
        return -errno;

    g_metrics.pwrite_calls.fetch_add(1, std::memory_order_relaxed);
    g_metrics.pwrite_bytes.fetch_add(ctx->buf_used, std::memory_order_relaxed);

    // No fsync here. Durability is provided by the single fdatasync in
    // logfs_flush (once per close). Syncing inside flush_buffer_locked would
    // fire on every 4 KB chunk and every background-thread tick, producing
    // one ext4 journal commit per page — the root cause of the WAF inflation.
    ctx->buf_offset += static_cast<off_t>(ctx->buf_used);
    ctx->buf_used = 0;
    return 0;
}

} // namespace logfs
