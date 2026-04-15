#pragma once

#include <atomic>
#include <cstdint>

namespace logfs {

// ---------------------------------------------------------------------------
// Lightweight I/O metrics — all atomic counters, relaxed ordering.
// Read by the flush thread every METRICS_DUMP_SEC seconds and dumped
// to /tmp/smartslc-metrics.log.  Reset on daemon restart.
// ---------------------------------------------------------------------------
struct Metrics {
    std::atomic<uint64_t> fuse_writes{0};       // logfs_write calls from apps
    std::atomic<uint64_t> fuse_bytes_in{0};     // total bytes received from apps
    std::atomic<uint64_t> pwrite_calls{0};      // pwrite() to real FS (all paths)
    std::atomic<uint64_t> pwrite_bytes{0};      // total bytes pwritten to real FS
    std::atomic<uint64_t> flush_calls{0};       // logfs_flush callbacks (one per close)
    std::atomic<uint64_t> fsync_noop{0};        // app fsync() calls intercepted (no-op'd)
    std::atomic<uint64_t> nonseq_flushes{0};    // non-sequential offset detected → pre-flush
    std::atomic<uint64_t> bg_flushes{0};        // flush-thread partial flushes
    std::atomic<uint64_t> open_calls{0};        // logfs_open + logfs_create combined
};

extern Metrics g_metrics;

} // namespace logfs
