#pragma once

#include <atomic>
#include <thread>

namespace logfs {

// ---------------------------------------------------------------------------
// FlushThread — background thread that periodically flushes stale buffers.
//
// Every FLUSH_INTERVAL_SEC seconds the thread scans all open FileContexts.
// Any buffer that is non-empty and has not received a write for at least
// FLUSH_INTERVAL_SEC seconds is flushed to disk, ensuring that sparse-write
// log files are persisted promptly even when < 4 KB of data is buffered.
//
// Lock ordering to avoid deadlock:
//   g_list_lock  →  FileContext::lock   (flush thread, ctx_list_add/remove)
//   FileContext::lock  →  (no g_list_lock)  (all FUSE I/O callbacks)
//
// The flush thread uses try_lock on each per-file mutex so it never blocks
// an active FUSE I/O callback.
// ---------------------------------------------------------------------------
class FlushThread {
public:
    FlushThread() noexcept;
    ~FlushThread();

    // Launch the background thread (call once before fuse_main)
    void start();

    // Signal the thread to stop and join (call after fuse_main returns)
    void stop();

    // Non-copyable / non-movable
    FlushThread(const FlushThread&)            = delete;
    FlushThread& operator=(const FlushThread&) = delete;

private:
    std::atomic<int> m_running;
    std::thread      m_thread;

    static void thread_func(FlushThread* self) noexcept;
};

} // namespace logfs
