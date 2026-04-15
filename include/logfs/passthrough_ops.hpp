#pragma once

#include "logfs_defs.hpp"   // ensures FUSE_USE_VERSION is set before fuse.h

namespace logfs {

// FUSE operations table — defined and populated in passthrough_ops.cpp
extern struct fuse_operations logfs_ops;

} // namespace logfs
