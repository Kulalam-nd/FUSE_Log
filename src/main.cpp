#include "logfs/logfs.hpp"

#include <cstdio>
#include <cstdlib>
#include <sys/stat.h>

// ---------------------------------------------------------------------------
// Global instances
// ---------------------------------------------------------------------------
namespace logfs { Metrics g_metrics; }
static logfs::FlushThread g_flush_thread;

// ---------------------------------------------------------------------------
// main
// ---------------------------------------------------------------------------
int main(int argc, char* argv[])
{
    // Check whether primary storage is reachable; start in fallback if not
    struct stat st{};
    if (::stat(logfs::PRIMARY_DIR, &st) == -1) {
        std::fprintf(stderr,
                     "%s: %s not available, starting in fallback mode\n",
                     logfs::DAEMON_NAME, logfs::PRIMARY_DIR);
        logfs::g_use_fallback.store(1, std::memory_order_release);
        ::mkdir(logfs::FALLBACK_DIR, 0755);
    }

    // Launch the background time-bound flush thread
    g_flush_thread.start();

    // Mount FUSE filesystem — blocks until the mount point is unmounted
    int ret = fuse_main(argc, argv, &logfs::logfs_ops, nullptr);

    // Signal flush thread to drain and exit cleanly
    g_flush_thread.stop();

    return ret;
}
