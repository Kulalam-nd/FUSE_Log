cmake_minimum_required(VERSION 3.16)

# Placeholder — unit test targets will be added in Phase 4.
# Each test links against a logfs_core OBJECT library so it can exercise
# individual modules without mounting a real FUSE filesystem.

# Example structure (uncomment when implementing):
#
# add_library(logfs_core OBJECT
#     ${CMAKE_SOURCE_DIR}/src/file_context.cpp
#     ${CMAKE_SOURCE_DIR}/src/fallback.cpp
#     ${CMAKE_SOURCE_DIR}/src/buffer_manager.cpp
#     ${CMAKE_SOURCE_DIR}/src/flush_thread.cpp
#     ${CMAKE_SOURCE_DIR}/src/passthrough_ops.cpp
# )
# target_include_directories(logfs_core PUBLIC ${CMAKE_SOURCE_DIR}/include)
# target_link_libraries(logfs_core PUBLIC ${FUSE3_LIBRARIES} Threads::Threads)
#
# function(add_logfs_test name)
#     add_executable(${name} ${name}.cpp)
#     target_link_libraries(${name} PRIVATE logfs_core)
#     add_test(NAME ${name} COMMAND ${name})
# endfunction()
#
# add_logfs_test(test_buffer)
# add_logfs_test(test_flush_thread)
# add_logfs_test(test_fallback)
# add_logfs_test(test_integration)
