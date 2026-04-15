# ---------------------------------------------------------------------------
# CMake toolchain — Qualcomm Snapdragon (Krait / Kryo cores, aarch64)
# Uses zig cc as cross-compiler targeting glibc 2.17 exactly.
# All symbols will be GLIBC_2.17 or earlier → runs on device's glibc 2.26.
#
# Prerequisite: zig 0.13.0 extracted at /tmp/zig-linux-x86_64-0.13.0/
#   wget -O /tmp/zig.tar.xz https://ziglang.org/download/0.13.0/zig-linux-x86_64-0.13.0.tar.xz
#   tar xf /tmp/zig.tar.xz -C /tmp
# ---------------------------------------------------------------------------

set(CMAKE_SYSTEM_NAME      Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)

set(ZIG "/tmp/zig-linux-x86_64-0.13.0/zig")

# zig cc/c++ -target aarch64-linux-gnu.2.17
set(CMAKE_C_COMPILER   ${ZIG} cc  -target aarch64-linux-gnu.2.17)
set(CMAKE_CXX_COMPILER ${ZIG} c++ -target aarch64-linux-gnu.2.17)
set(CMAKE_AR           ${ZIG} ar)
set(CMAKE_STRIP        aarch64-linux-gnu-strip)

set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
