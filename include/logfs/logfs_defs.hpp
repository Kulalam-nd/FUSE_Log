#pragma once

// Must be defined before including fuse.h
#define FUSE_USE_VERSION 35
#include <fuse3/fuse.h>

#include <climits>
#include <cstddef>
#include <ctime>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

namespace logfs {

// ---------------------------------------------------------------------------
// Fixed WAF-reduction parameters — do NOT change
// ---------------------------------------------------------------------------
constexpr std::size_t  BUFFER_SIZE        = 4096U;  // NAND flash page size (bytes)
constexpr unsigned int FLUSH_INTERVAL_SEC = 1U;     // time-bound flush (seconds)
constexpr unsigned int METRICS_DUMP_SEC   = 60U;    // metrics log interval (seconds)

// ---------------------------------------------------------------------------
// Krait (QCS605) path configuration
//   PRIMARY_DIR  — physical backing store on /data ext4 partition
//   FALLBACK_DIR — volatile tmpfs fallback on /run
//   Mount point is passed as argv[1] to fuse_main(), not compiled in.
// ---------------------------------------------------------------------------
constexpr const char*  PRIMARY_DIR        = "/data/nd_files/log_real";
constexpr const char*  FALLBACK_DIR       = "/run/log-fallback";
constexpr const char*  DAEMON_NAME        = "smartslc-fs";

} // namespace logfs
