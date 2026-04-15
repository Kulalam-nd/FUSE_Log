#pragma once

// -----------------------------------------------------------------------
// Fixed WAF-reduction parameters — do NOT change
// -----------------------------------------------------------------------
#define LOGFS_BUFFER_SIZE         4096    // NAND flash page size (bytes)
#define LOGFS_FLUSH_INTERVAL_SEC  1       // time-bound flush period (seconds)

// -----------------------------------------------------------------------
// Krait (QCS605) path configuration
//   MOUNT_POINT  — FUSE intercepts all I/O here (existing log dir)
//   PRIMARY_DIR  — physical backing store on /data ext4 partition
//   FALLBACK_DIR — volatile tmpfs fallback on /run
// -----------------------------------------------------------------------
#define LOGFS_MOUNT_POINT         "/data/nd_files/log"
#define LOGFS_PRIMARY_DIR         "/data/nd_files/log_real"
#define LOGFS_FALLBACK_DIR        "/run/log-fallback"

// Binary and service identity
#define LOGFS_DAEMON_NAME         "smartslc-fs"
