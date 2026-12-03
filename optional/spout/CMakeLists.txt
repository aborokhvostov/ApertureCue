cmake_minimum_required(VERSION 3.23)
project(ApertureCueSpoutProbe LANGUAGES CXX)

if(NOT WIN32 OR NOT EXISTS "${SPOUT_SDK}/SPOUTSDK/SpoutDirectX/SpoutDX/SpoutDX.h")
  message(FATAL_ERROR "A Windows host and a Spout2 source checkout in SPOUT_SDK are required")
endif()

set(SPOUT_BUILD_SPOUTDX ON CACHE BOOL "Build the upstream DirectX library")
set(SPOUT_BUILD_LIBRARY OFF CACHE BOOL "Build the upstream C wrapper")
set(SPOUT_BUILD_CMT OFF CACHE BOOL "Use the same Visual C++ runtime as this executable")
add_subdirectory("${SPOUT_SDK}" spout EXCLUDE_FROM_ALL)

add_executable(aperturecue-spout-probe Probe.cpp)
target_compile_features(aperturecue-spout-probe PRIVATE cxx_std_17)
target_compile_definitions(aperturecue-spout-probe PRIVATE SPOUT_BUILD_STATIC NOMINMAX)
target_link_libraries(aperturecue-spout-probe PRIVATE SpoutDX_static d3d11)
