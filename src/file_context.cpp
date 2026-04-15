#include "logfs/logfs.hpp"

namespace logfs {

// ---------------------------------------------------------------------------
// Global state
// ---------------------------------------------------------------------------
std::mutex   g_list_lock;
FileContext* g_list_head = nullptr;

// ---------------------------------------------------------------------------
// FileContext constructor
// ---------------------------------------------------------------------------
// Defined inline in the header via the struct body, but the explicit
// zero-initialisation of buf is placed there to keep the header readable.

// ---------------------------------------------------------------------------
// ctx_list_add — prepend ctx to the global doubly-linked list
// ---------------------------------------------------------------------------
void ctx_list_add(FileContext* ctx) noexcept
{
    std::lock_guard<std::mutex> guard(g_list_lock);
    ctx->next = g_list_head;
    ctx->prev = nullptr;
    if (g_list_head)
        g_list_head->prev = ctx;
    g_list_head = ctx;
}

// ---------------------------------------------------------------------------
// ctx_list_remove — unlink ctx from the global doubly-linked list
// ---------------------------------------------------------------------------
void ctx_list_remove(FileContext* ctx) noexcept
{
    std::lock_guard<std::mutex> guard(g_list_lock);
    if (ctx->prev) ctx->prev->next = ctx->next;
    if (ctx->next) ctx->next->prev = ctx->prev;
    if (g_list_head == ctx)
        g_list_head = ctx->next;
}

} // namespace logfs
