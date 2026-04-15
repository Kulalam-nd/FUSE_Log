# ---------------------------------------------------------------------------
# CMake toolchain — NVIDIA Tegra (Jetson Nano / Xavier / Orin)
# Target arch  : aarch64-linux-gnu
# Usage        : cmake -B build -DCMAKE_TOOLCHAIN_FILE=cmake/toolchains/tegra.cmake
# ---------------------------------------------------------------------------

set(CMAKE_SYSTEM_NAME      Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)

# Cross-compiler prefix
# Install on host: sudo apt install gcc-aarch64-linux-gnu g++-aarch64-linux-gnu
set(TOOLCHAIN_PREFIX aarch64-linux-gnu)

set(CMAKE_C_COMPILER    ${TOOLCHAIN_PREFIX}-gcc)
set(CMAKE_CXX_COMPILER  ${TOOLCHAIN_PREFIX}-g++)
set(CMAKE_STRIP         ${TOOLCHAIN_PREFIX}-strip)
set(CMAKE_AR            ${TOOLCHAIN_PREFIX}-ar)
set(CMAKE_RANLIB        ${TOOLCHAIN_PREFIX}-ranlib)

# Optional: set to the Tegra sysroot if cross-compiling against Jetson SDK
# set(CMAKE_SYSROOT /opt/nvidia/tegra-sysroot)

# Tegra-specific compile flags (Cortex-A57 / A78 depending on generation)
# Uncomment and adjust for the exact Tegra board in use:
# set(CMAKE_CXX_FLAGS_INIT "-mcpu=cortex-a57 -mtune=cortex-a57")

set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
