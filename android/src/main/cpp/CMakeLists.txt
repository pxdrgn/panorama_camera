cmake_minimum_required(VERSION 3.10)
project(panorama_camera C)

# The stitching core is shared with iOS. It lives there because Swift Package Manager cannot reach outside its package.
set(CORE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../../../ios/panorama_camera/Sources/pano_core)

add_library(panorama_camera SHARED pano_jni.c ${CORE_DIR}/pano_core.c)
target_include_directories(panorama_camera PRIVATE ${CORE_DIR}/include)
# Debug builds default to no optimisation, too slow for code that runs on every camera frame.
target_compile_options(panorama_camera PRIVATE -O2 -Wall)
# 16 KB pages, required by Google Play; the default only from NDK 28 on.
target_link_options(panorama_camera PRIVATE -Wl,-z,max-page-size=16384)
