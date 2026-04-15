#pragma once

namespace logfs {

struct FileContext;

// ---------------------------------------------------------------------------
// Flush buffered data in ctx->buf to the underlying file descriptor.
//
// PRECONDITION: caller must hold ctx->lock.
// Returns 0 on success, negative errno value on failure.
// On success, ctx->buf_used is reset to 0.
// ---------------------------------------------------------------------------
int flush_buffer_locked(FileContext* ctx) noexcept;

} // namespace logfs
