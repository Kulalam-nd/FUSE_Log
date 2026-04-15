#pragma once

#include "logfs_defs.hpp"

#include <cstring>
#include <ctime>
#include <mutex>

namespace logfs {

// ---------------------------------------------------------------------------
// Per-file context — one instance per open file handle
// ---------------------------------------------------------------------------
struct FileContext {
    int          fd;                    // Underlying real-FS file descriptor
    std::mutex   lock;                  // Protects buf, buf_used, buf_offset, last_write
    std::size_t  buf_used;             // Bytes currently in buffer
    off_t        buf_offset;           // File offset where buf[0] maps to
    char         buf[BUFFER_SIZE];     // 4 KB write buffer
    std::time_t  last_write;           // Timestamp of most recent write
    FileContext* prev;                 // Doubly-linked list — previous node
    FileContext* next;                 // Doubly-linked list — next node

    FileContext() noexcept
        : fd(-1), buf_used(0), buf_offset(0), last_write(0), prev(nullptr), next(nullptr)
    {
        std::memset(buf, 0, sizeof(buf));
    }

    ~FileContext() = default;

    // Non-copyable / non-movable (std::mutex is neither)
    FileContext(const FileContext&)            = delete;
    FileContext& operator=(const FileContext&) = delete;
    FileContext(FileContext&&)                 = delete;
    FileContext& operator=(FileContext&&)      = delete;
};

// ---------------------------------------------------------------------------
// Global doubly-linked list of all open FileContext objects
// ---------------------------------------------------------------------------
extern std::mutex   g_list_lock;
extern FileContext* g_list_head;

// O(1) prepend — acquires g_list_lock internally
void ctx_list_add(FileContext* ctx) noexcept;

// O(1) removal — acquires g_list_lock internally
void ctx_list_remove(FileContext* ctx) noexcept;

} // namespace logfs
