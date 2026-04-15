cmake_minimum_required(VERSION 3.16)
project(fuse_logfs VERSION 1.0.0 LANGUAGES CXX)

# ---------------------------------------------------------------------------
# Language standard
# ---------------------------------------------------------------------------
set(CMAKE_CXX_STANDARD 14)    # GCC 6.4 (device) fully supports C++14
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# ---------------------------------------------------------------------------
# Dependencies
# ---------------------------------------------------------------------------
find_package(Threads REQUIRED)

# Cross-compile override: pass -DFUSE3_LIBDIR=... -DFUSE3_INCDIR=... to cmake
# when pkg-config cannot find the cross-built libfuse (e.g. krait toolchain).
if(FUSE3_LIBDIR AND FUSE3_INCDIR)
    message(STATUS "Using explicit FUSE3 paths: lib=${FUSE3_LIBDIR} inc=${FUSE3_INCDIR}")
    set(FUSE3_INCLUDE_DIRS "${FUSE3_INCDIR}")
    set(FUSE3_LIBRARIES    "${FUSE3_LIBDIR}/libfuse3.so")
    set(FUSE3_CFLAGS_OTHER "")
else()
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(FUSE3 REQUIRED fuse3)
endif()

# ---------------------------------------------------------------------------
# Sources
# ---------------------------------------------------------------------------
set(LOGFS_SOURCES
    src/main.cpp
    src/file_context.cpp
    src/fallback.cpp
    src/buffer_manager.cpp
    src/flush_thread.cpp
    src/passthrough_ops.cpp
)

# ---------------------------------------------------------------------------
# Target
# ---------------------------------------------------------------------------
add_executable(smartslc-fs ${LOGFS_SOURCES})

target_include_directories(smartslc-fs
    PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/include
        ${FUSE3_INCLUDE_DIRS}
)

target_compile_options(smartslc-fs
    PRIVATE
        ${FUSE3_CFLAGS_OTHER}
        -Wall
        -Wextra
        -Wpedantic
        -Wno-unused-parameter
)

target_link_libraries(smartslc-fs
    PRIVATE
        ${FUSE3_LIBRARIES}
        Threads::Threads
)

# ---------------------------------------------------------------------------
# Tests (opt-in)
# ---------------------------------------------------------------------------
option(BUILD_TESTS "Build unit tests" OFF)
if(BUILD_TESTS)
    enable_testing()
    add_subdirectory(tests)
endif()

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------
install(TARGETS smartslc-fs
    RUNTIME DESTINATION bin
)
install(FILES systemd/smartslc-fs.service
    DESTINATION lib/systemd/system
)
install(FILES config/logfs.conf
    DESTINATION etc
    RENAME smartslc-fs.conf
)
