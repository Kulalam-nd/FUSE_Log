#pragma once

#include "logfs_defs.hpp"

#include <atomic>

namespace logfs {

// ---------------------------------------------------------------------------
// Atomic flag — 0: using primary storage, 1: using fallback
// ---------------------------------------------------------------------------
extern std::atomic<int> g_use_fallback;

// Resolve a FUSE virtual path to the real filesystem path.
// Reads g_use_fallback atomically to select the backing directory.
void full_path(char dest[PATH_MAX], const char* path) noexcept;

// Atomically switch to fallback storage on the first critical I/O error.
// Idempotent: subsequent calls are no-ops.
void activate_fallback(const char* reason) noexcept;

// Return true when errno value indicates a hardware / storage failure
// (EIO, ENOSPC, EROFS, ENODEV) rather than a software error.
bool is_storage_failure(int err) noexcept;

} // namespace logfs
