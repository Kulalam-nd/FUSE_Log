#include "logfs/logfs.hpp"

#include <cerrno>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <unistd.h>

namespace logfs {

// ---------------------------------------------------------------------------
// FlushThread
// ---------------------------------------------------------------------------

FlushThread::FlushThread() noexcept : m_running{0} {}

FlushThread::~FlushThread()
{
    stop();
}

void FlushThread::start()
{
    m_running.store(1, std::memory_order_release);
    m_thread = std::thread(FlushThread::thread_func, this);
}

void FlushThread::stop()
{
    m_running.store(0, std::memory_order_release);
    if (m_thread.joinable())
        m_thread.join();
}

// ---------------------------------------------------------------------------
// thread_func — runs on the background flush thread
//
// Every FLUSH_INTERVAL_SEC seconds, iterate the global file-context list.
// For each context whose buffer is non-empty and has not been written to
// for at least FLUSH_INTERVAL_SEC, flush the buffer to disk.
//
// Lock ordering (never reversed — no deadlock risk):
//   g_list_lock  →  FileContext::lock (trylock — never blocks)
// ---------------------------------------------------------------------------
void FlushThread::thread_func(FlushThread* self) noexcept
{
    unsigned dump_counter = 0;

    while (self->m_running.load(std::memory_order_acquire)) {
        ::sleep(FLUSH_INTERVAL_SEC);
        std::time_t now = std::time(nullptr);

        // Hold the global list lock while traversing to prevent concurrent
        // insertions or deletions from corrupting the next pointer.
        std::unique_lock<std::mutex> list_guard(g_list_lock);

        FileContext* ctx = g_list_head;
        while (ctx) {
            // trylock: if a FUSE I/O callback holds this lock, skip the
            // file now and retry on the next timer cycle.
            if (ctx->lock.try_lock()) {
                if (ctx->buf_used > 0 &&
                    std::difftime(now, ctx->last_write) >= FLUSH_INTERVAL_SEC)
                {
                    int err = flush_buffer_locked(ctx);
                    if (err == 0) {
                        g_metrics.bg_flushes.fetch_add(1, std::memory_order_relaxed);
                    } else if (!g_use_fallback.load(std::memory_order_acquire) &&
                               is_storage_failure(-err))
                    {
                        activate_fallback(std::strerror(-err));
                    }
                }
                ctx->lock.unlock();
            }
            ctx = ctx->next;
        }
        list_guard.unlock();

        // -------------------------------------------------------------------
        // Periodic metrics dump (every METRICS_DUMP_SEC seconds)
        // Written to /tmp/smartslc-metrics.log (not stderr — stderr is
        // /dev/null on this device despite StandardError=journal).
        // -------------------------------------------------------------------
        ++dump_counter;
        if (dump_counter >= METRICS_DUMP_SEC) {
            dump_counter = 0;

            uint64_t in_b  = g_metrics.fuse_bytes_in.load(std::memory_order_relaxed);
            uint64_t out_b = g_metrics.pwrite_bytes.load(std::memory_order_relaxed);
            double   waf   = (in_b > 0)
                             ? static_cast<double>(out_b) / static_cast<double>(in_b)
                             : 0.0;

            FILE* mf = std::fopen("/tmp/smartslc-metrics.log", "a");
            if (mf) {
                std::fprintf(mf,
                    "%s: METRICS | wr=%llu in=%.2fMB pw=%llu out=%.2fMB "
                    "fl=%llu fsync_nop=%llu nonseq=%llu bg=%llu opens=%llu waf=%.3f\n",
                    DAEMON_NAME,
                    (unsigned long long)g_metrics.fuse_writes.load(std::memory_order_relaxed),
                    in_b  / (1024.0 * 1024.0),
                    (unsigned long long)g_metrics.pwrite_calls.load(std::memory_order_relaxed),
                    out_b / (1024.0 * 1024.0),
                    (unsigned long long)g_metrics.flush_calls.load(std::memory_order_relaxed),
                    (unsigned long long)g_metrics.fsync_noop.load(std::memory_order_relaxed),
                    (unsigned long long)g_metrics.nonseq_flushes.load(std::memory_order_relaxed),
                    (unsigned long long)g_metrics.bg_flushes.load(std::memory_order_relaxed),
                    (unsigned long long)g_metrics.open_calls.load(std::memory_order_relaxed),
                    waf);
                std::fclose(mf);
            }
        }
    }
}

} // namespace logfs
