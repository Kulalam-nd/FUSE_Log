#include "logfs/logfs.hpp"

#include <cerrno>
#include <cstdio>
#include <cstring>
#include <sys/stat.h>

namespace logfs {

// ---------------------------------------------------------------------------
// Global state
// ---------------------------------------------------------------------------
std::atomic<int> g_use_fallback{0};

// ---------------------------------------------------------------------------
// full_path — map FUSE virtual path to real FS path
// ---------------------------------------------------------------------------
void full_path(char dest[PATH_MAX], const char* path) noexcept
{
    const char* base = g_use_fallback.load(std::memory_order_acquire)
                       ? FALLBACK_DIR : PRIMARY_DIR;
    std::snprintf(dest, PATH_MAX, "%s%s", base, path);
}

// ---------------------------------------------------------------------------
// activate_fallback — atomically switch to fallback storage (once)
// ---------------------------------------------------------------------------
void activate_fallback(const char* reason) noexcept
{
    if (g_use_fallback.exchange(1, std::memory_order_acq_rel) == 0) {
        std::fprintf(stderr,
                     "%s: Activating fallback storage (%s)\n",
                     DAEMON_NAME, reason);
        ::mkdir(FALLBACK_DIR, 0755);
    }
}

// ---------------------------------------------------------------------------
// is_storage_failure — true if err represents a hardware/storage fault
// ---------------------------------------------------------------------------
bool is_storage_failure(int err) noexcept
{
    return (err == EIO || err == ENOSPC || err == EROFS || err == ENODEV);
}

} // namespace logfs
